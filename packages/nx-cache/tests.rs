// --- [COMPOSITION] ---------------------------------------------------------------------

use std::collections::BTreeMap;
use std::error::Error;
use std::io::{self, BufRead, BufReader, Read};
use std::iter;
use std::os::unix::fs::MetadataExt;
use std::path::Path;
use std::process::{Child, ChildStdout, Command, Stdio};

use blake3::Hasher;
use flate2::Compression;
use flate2::read::GzDecoder;
use flate2::write::GzEncoder;
use reqwest::StatusCode;
use reqwest::blocking::Client;
use rstest::rstest;
use tar::{Builder, EntryType, Header};
use tempfile::TempDir;
use walkdir::WalkDir;

// --- [CONSTANTS] -----------------------------------------------------------------------

const TOKEN: &str = "suite";
const BLOCK: usize = 4 << 10;
const LARGE: usize = 8 << 20;

// --- [TYPES] ---------------------------------------------------------------------------

type Archive = Builder<GzEncoder<Vec<u8>>>;
type Outcome = Result<(), Box<dyn Error>>;

// --- [SERVICES] ------------------------------------------------------------------------

#[derive(Debug)]
struct Server {
    process: Child,
    _log: BufReader<ChildStdout>,
    client: Client,
    address: String,
}

impl Server {
    fn start(mut command: Command, folder: &Path) -> Result<Self, Box<dyn Error>> {
        let mut process = command
            .args(["--bind-address", "127.0.0.1", "--port", "0"])
            .args(["--service-access-token", TOKEN, "--cache-directory"])
            .arg(folder)
            .env("OTEL_SDK_DISABLED", "true")
            .env("NO_COLOR", "1")
            .stdout(Stdio::piped())
            .spawn()?;
        let mut log = BufReader::new(process.stdout.take().ok_or("no log")?);
        let address = iter::from_fn(|| {
            let mut line = String::new();
            (log.read_line(&mut line).ok()? > 0).then_some(line)
        })
        .find_map(|line| {
            let (_, address) = line.split_once("address=")?;
            Some(address.trim().to_owned())
        })
        .ok_or("server never listened")?;
        Ok(Self {
            process,
            _log: log,
            client: Client::new(),
            address,
        })
    }

    fn over(folder: &Path) -> Result<Self, Box<dyn Error>> {
        Self::start(Command::new(env!("CARGO_BIN_EXE_nx-cache")), folder)
    }

    fn on_disk_of(size: usize, folder: &Path) -> Result<Self, Box<dyn Error>> {
        let mounted = format!(
            r#"mount -t tmpfs -o size={size} tmpfs '{}' && exec "$0" "$@""#,
            folder.display()
        );
        let mut command = Command::new("unshare");
        command
            .args(["--user", "--map-root-user", "--mount", "sh", "-c", &mounted])
            .arg(env!("CARGO_BIN_EXE_nx-cache"));
        Self::start(command, folder)
    }

    fn url(&self, hash: &str) -> String {
        format!("http://{}/v1/cache/{hash}", self.address)
    }

    fn put(&self, hash: &str, archive: &[u8]) -> reqwest::Result<StatusCode> {
        self.client
            .put(self.url(hash))
            .bearer_auth(TOKEN)
            .body(archive.to_vec())
            .send()
            .map(|answer| answer.status())
    }

    fn get(&self, hash: &str) -> Result<(StatusCode, Vec<u8>), Box<dyn Error>> {
        let answer = self.client.get(self.url(hash)).bearer_auth(TOKEN).send()?;
        let status = answer.status();
        let body = answer.bytes()?;
        Ok((
            status,
            status
                .is_success()
                .then(|| unpacked(&body))
                .transpose()?
                .unwrap_or_default(),
        ))
    }
}

impl Drop for Server {
    fn drop(&mut self) {
        _ = self.process.kill();
        _ = self.process.wait();
    }
}

// --- [OPERATIONS] ----------------------------------------------------------------------

fn noise(seed: &str, length: usize) -> Vec<u8> {
    let mut bytes = vec![0; length];
    Hasher::new()
        .update(seed.as_bytes())
        .finalize_xof()
        .fill(&mut bytes);
    bytes
}

fn file(archive: &mut Archive, path: &str, content: &[u8]) -> io::Result<()> {
    let mut header = Header::new_gnu();
    header.set_mode(0o644);
    header.set_size(content.len() as u64);
    archive.append_data(&mut header, path, content)
}

fn packed(fill: impl FnOnce(&mut Archive) -> io::Result<()>) -> io::Result<Vec<u8>> {
    let mut archive = Builder::new(GzEncoder::new(Vec::new(), Compression::fast()));
    fill(&mut archive)?;
    archive.into_inner()?.finish()
}

fn unpacked(archive: &[u8]) -> io::Result<Vec<u8>> {
    let mut bytes = Vec::new();
    GzDecoder::new(archive)
        .read_to_end(&mut bytes)
        .map(|_| bytes)
}

fn change(archive: &mut [u8], at: fn(usize) -> usize) {
    let at = at(archive.len());
    archive.get_mut(at).into_iter().for_each(|byte| *byte ^= 1);
}

fn stored(folder: &Path) -> Result<u64, walkdir::Error> {
    let files = WalkDir::new(folder)
        .into_iter()
        .map(|entry| entry?.metadata())
        .collect::<Result<Vec<_>, _>>()?;
    Ok(files
        .into_iter()
        .filter(std::fs::Metadata::is_file)
        .map(|file| (file.ino(), file.len()))
        .collect::<BTreeMap<_, _>>()
        .into_values()
        .sum())
}

// --- [TESTS] ---------------------------------------------------------------------------

#[rstest]
#[case::of_nothing(|_: &mut Archive| Ok(()))]
#[case::of_files_around_one_disk_block(|archive: &mut Archive| {
    [0, 1, BLOCK - 1, BLOCK, BLOCK + 1]
        .into_iter()
        .try_for_each(|length| file(archive, &format!("file-{length}"), &noise("block", length)))
})]
#[case::of_folders_links_and_names_no_header_holds(|archive: &mut Archive| {
    let long = "folder/".repeat(40);
    let mut header = Header::new_gnu();
    header.set_size(0);
    header.set_entry_type(EntryType::Directory);
    archive.append_data(&mut header, &long, io::empty())?;
    header.set_entry_type(EntryType::Symlink);
    archive.append_link(&mut header, "link", &long)?;
    file(archive, &format!("{long}file"), &noise("long", 3 * BLOCK))
})]
#[case::of_thousands_of_small_files(|archive: &mut Archive| {
    (0..4_000).try_for_each(|index| file(archive, &format!("{index}"), &noise(&index.to_string(), 700)))
})]
#[case::of_one_large_file_between_small_ones(|archive: &mut Archive| {
    file(archive, "first", b"first")?;
    file(archive, "large", &noise("large", LARGE))?;
    file(archive, "last", b"last")
})]
fn result_reads_back_as_the_bytes_sent(
    #[case] fill: fn(&mut Archive) -> io::Result<()>,
) -> Outcome {
    let folder = TempDir::new()?;
    let server = Server::over(folder.path())?;
    let sent = packed(fill)?;

    assert_eq!(server.put("result", &sent)?, StatusCode::OK);
    let (status, read) = server.get("result")?;
    assert_eq!(status, StatusCode::OK);
    assert!(read == unpacked(&sent)?, "{} bytes read back", read.len());
    Ok(())
}

#[test]
fn file_that_results_share_takes_its_space_once() -> Outcome {
    let folder = TempDir::new()?;
    let shared = noise("shared", LARGE);
    let result = |name: &str| {
        packed(|archive| {
            file(archive, "own", &noise(name, BLOCK * 16 + name.len()))?;
            file(archive, &format!("{name}/library"), &shared)
        })
    };
    let [first, second] = [result("first")?, result("second")?];
    let held = Server::over(folder.path())?.put("first", &first)?;
    let before = stored(folder.path())?;
    let server = Server::over(folder.path())?;

    assert_eq!([held, server.put("second", &second)?], [StatusCode::OK; 2]);
    let added = stored(folder.path())? - before;
    assert!(added < (BLOCK * 32) as u64, "{added} bytes added");
    for (hash, sent) in [("first", first), ("second", second)] {
        assert!(server.get(hash)?.1 == unpacked(&sent)?, "{hash} differs");
    }
    Ok(())
}

#[rstest]
#[case::cut_in_its_header(|archive: &mut Vec<u8>| archive.truncate(5))]
#[case::cut_inside_a_file(|archive: &mut Vec<u8>| archive.truncate(archive.len() / 2))]
#[case::cut_before_its_length(|archive: &mut Vec<u8>| archive.truncate(archive.len() - 4))]
#[case::changed_inside_a_file(|archive: &mut Vec<u8>| change(archive, |length| length / 2))]
#[case::changed_in_its_checksum(|archive: &mut Vec<u8>| change(archive, |length| length - 6))]
fn damaged_result_is_refused_and_leaves_nothing(#[case] damage: fn(&mut Vec<u8>)) -> Outcome {
    let folder = TempDir::new()?;
    let server = Server::over(folder.path())?;
    let whole = packed(|archive| {
        file(archive, "first", &noise("first", BLOCK * 64))?;
        file(archive, "second", &noise("second", BLOCK * 64))
    })?;
    let mut damaged = whole.clone();
    damage(&mut damaged);

    assert_eq!(
        (
            server.put("result", &damaged)?,
            server.get("result")?.0,
            stored(folder.path())?
        ),
        (StatusCode::BAD_REQUEST, StatusCode::NOT_FOUND, 0)
    );
    assert_eq!(server.put("result", &whole)?, StatusCode::OK);
    assert!(server.get("result")?.1 == unpacked(&whole)?);
    Ok(())
}

#[test]
fn repeated_result_is_answered_as_held_once_its_client_has_sent_it_whole() -> Outcome {
    let folder = TempDir::new()?;
    let server = Server::over(folder.path())?;
    let large = packed(|archive| file(archive, "large", &noise("large", 4 * LARGE)))?;

    let answers = iter::repeat_with(|| server.put("result", &large))
        .take(6)
        .collect::<Result<Vec<_>, _>>()?;
    assert_eq!(
        answers,
        [[StatusCode::OK].as_slice(), &[StatusCode::CONFLICT; 5]].concat()
    );
    Ok(())
}

#[test]
fn results_read_longest_ago_make_room_on_a_full_disk() -> Outcome {
    let folder = TempDir::new()?;
    let server = Server::on_disk_of(12 * LARGE, folder.path())?;
    let shared = noise("shared", LARGE / 8);
    let results = (0..12)
        .map(|index| {
            let hash = format!("result-{index}");
            let archive = packed(|archive| {
                file(archive, "library", &shared)?;
                file(archive, "own", &noise(&hash, LARGE))
            })?;
            Ok((hash, archive))
        })
        .collect::<io::Result<Vec<_>>>()?;
    let ((read, content), later) = results.split_first().ok_or("no result")?;

    assert_eq!(server.put(read, content)?, StatusCode::OK);
    for (hash, archive) in later {
        assert_eq!(server.put(hash, archive)?, StatusCode::OK, "{hash}");
        assert!(server.get(read)?.1 == unpacked(content)?, "after {hash}");
    }
    let held = later
        .iter()
        .map(|(hash, archive)| {
            let (status, content) = server.get(hash)?;
            Ok((status.is_success(), content == unpacked(archive)?))
        })
        .collect::<Result<Vec<_>, Box<dyn Error>>>()?;
    assert!(held.is_sorted(), "{held:?}");
    assert!(held.iter().all(|(held, whole)| held == whole), "{held:?}");
    assert_eq!(
        [held.first(), held.last()],
        [Some(&(false, false)), Some(&(true, true))]
    );
    Ok(())
}
