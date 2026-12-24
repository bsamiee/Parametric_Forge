// --- [COMPOSITION] ---------------------------------------------------------------------

use std::collections::BTreeMap;
use std::error::Error;
use std::fs::File;
use std::io::{self, BufRead, BufReader, Cursor, Read};
use std::iter;
use std::os::unix::fs::MetadataExt;
use std::path::Path;
use std::process::{Child, ChildStdout, Command, ExitStatus, Stdio};
use std::thread;

use blake3::{Hash, Hasher};
use flate2::Compression;
use flate2::read::GzDecoder;
use flate2::write::GzEncoder;
use reqwest::StatusCode;
use reqwest::blocking::{Body, Client, RequestBuilder};
use rstest::rstest;
use rustix::process::{Pid, Signal, kill_process};
use tar::{Builder, Header};
use tempfile::TempDir;
use walkdir::WalkDir;

// --- [CONSTANTS] -----------------------------------------------------------------------

const TOKEN: &str = "suite";
const BLOCK: usize = 4 << 10;
const LARGE: usize = 1 << 20;
const TRAILER: usize = 8;

// --- [TYPES] ---------------------------------------------------------------------------

type Outcome<T = ()> = Result<T, Box<dyn Error>>;

// --- [SERVICES] ------------------------------------------------------------------------

#[derive(Debug)]
struct Server {
    process: Child,
    _log: BufReader<ChildStdout>,
    client: Client,
    address: String,
}

impl Server {
    fn start(mut command: Command, folder: &Path) -> Outcome<Self> {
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

    fn over(folder: &Path) -> Outcome<Self> {
        Self::start(Command::new(env!("CARGO_BIN_EXE_nx-cache")), folder)
    }

    fn on_disk_of(size: usize, folder: &Path) -> Outcome<Self> {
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

    fn stop(mut self) -> Outcome<ExitStatus> {
        kill_process(Pid::from_child(&self.process), Signal::TERM)?;
        Ok(self.process.wait()?)
    }

    fn url(&self, hash: &str) -> String {
        format!("http://{}/v1/cache/{hash}", self.address)
    }

    fn put(&self, hash: &str, archive: impl Into<Body>) -> reqwest::Result<StatusCode> {
        self.client
            .put(self.url(hash))
            .bearer_auth(TOKEN)
            .body(archive)
            .send()
            .map(|answer| answer.status())
    }

    fn get(&self, hash: &str) -> Outcome<Option<Hash>> {
        let answer = self.client.get(self.url(hash)).bearer_auth(TOKEN).send()?;
        match answer.status() {
            StatusCode::NOT_FOUND => Ok(None),
            _ => Ok(Some(content(&answer.error_for_status()?.bytes()?)?)),
        }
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

fn packed<'content>(
    files: impl IntoIterator<Item = (&'content str, &'content [u8])>,
) -> io::Result<Vec<u8>> {
    let mut archive = Builder::new(GzEncoder::new(Vec::new(), Compression::fast()));
    files.into_iter().try_for_each(|(path, content)| {
        let mut header = Header::new_gnu();
        header.set_mode(0o644);
        header.set_size(content.len() as u64);
        archive.append_data(&mut header, path, content)
    })?;
    archive.into_inner()?.finish()
}

fn content(archive: &[u8]) -> io::Result<Hash> {
    Ok(Hasher::new()
        .update_reader(GzDecoder::new(archive))?
        .finalize())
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
#[case::of_no_file(Vec::new())]
#[case::of_files_around_a_disk_block_and_thousands_of_small_ones(
    [vec![0, 1, BLOCK - 1, BLOCK, BLOCK + 1, LARGE], vec![700; 4_000]].concat()
)]
fn result_reads_back_as_the_bytes_sent(#[case] sizes: Vec<usize>) -> Outcome {
    let folder = TempDir::new()?;
    let server = Server::over(folder.path())?;
    let files = sizes
        .into_iter()
        .enumerate()
        .map(|(index, size)| (index.to_string(), noise(&index.to_string(), size)))
        .collect::<Vec<_>>();
    let sent = packed(files.iter().map(|(path, content)| (&**path, &**content)))?;

    assert_eq!(server.put("result", sent.clone())?, StatusCode::OK);
    assert_eq!(server.get("result")?, Some(content(&sent)?));
    Ok(())
}

#[test]
fn file_that_results_hold_takes_its_space_once() -> Outcome {
    let folder = TempDir::new()?;
    let shared = noise("shared", LARGE);
    let [first, second] = [
        packed([("odd", &b"odd"[..]), ("a", &shared), ("b", &shared)])?,
        packed([("library", &*shared)])?,
    ];

    let answer = Server::over(folder.path())?.put("first", first.clone())?;
    let server = Server::over(folder.path())?;
    assert_eq!(
        [answer, server.put("second", second.clone())?],
        [StatusCode::OK; 2]
    );

    let space = stored(folder.path())?;
    assert!(
        space < 2 * LARGE as u64,
        "{space} bytes hold {LARGE} shared"
    );
    assert_eq!(server.get("first")?, Some(content(&first)?));
    assert_eq!(server.get("second")?, Some(content(&second)?));
    Ok(())
}

#[rstest]
#[case::empty(|_: &[u8]| Vec::new())]
#[case::cut_inside_a_file(|whole: &[u8]| whole.iter().copied().take(whole.len() / 2).collect())]
#[case::cut_before_its_trailer(|whole: &[u8]| whole.iter().copied().take(whole.len() - TRAILER).collect())]
#[case::changed_inside_a_file(|whole: &[u8]| {
    whole.iter().enumerate().map(|(at, byte)| byte ^ u8::from(at == whole.len() / 2)).collect()
})]
#[case::followed_by_other_bytes(|whole: &[u8]| [whole, b"other"].concat())]
fn damaged_result_is_refused_and_leaves_nothing(#[case] damage: fn(&[u8]) -> Vec<u8>) -> Outcome {
    let folder = TempDir::new()?;
    let server = Server::over(folder.path())?;
    let whole = packed([
        ("first", &*noise("first", LARGE)),
        ("second", &noise("second", LARGE)),
    ])?;

    assert_eq!(
        (
            server.put("result", damage(&whole))?,
            stored(folder.path())?
        ),
        (StatusCode::BAD_REQUEST, 0)
    );
    assert_eq!(server.put("result", whole.clone())?, StatusCode::OK);
    assert_eq!(server.get("result")?, Some(content(&whole)?));
    Ok(())
}

#[test]
fn result_whose_client_leaves_before_its_end_leaves_nothing() -> Outcome {
    let folder = TempDir::new()?;
    let server = Server::over(folder.path())?;
    let whole = packed([("file", &*noise("file", LARGE))])?;

    let received = Cursor::new(whole.clone()).take((whole.len() - TRAILER) as u64);
    let unreadable = File::open(folder.path())?;
    let cut = Body::sized(received.chain(unreadable), whole.len() as u64);
    assert!(server.put("result", cut).is_err());
    server.stop()?;
    assert_eq!(stored(folder.path())?, 0);
    let server = Server::over(folder.path())?;
    assert_eq!(server.put("result", whole)?, StatusCode::OK);
    Ok(())
}

#[test]
fn result_is_read_by_anyone_and_written_with_the_token_alone() -> Outcome {
    let folder = TempDir::new()?;
    let server = Server::over(folder.path())?;
    let whole = packed([("file", &*noise("file", 64 * LARGE))])?;
    let put = |token: Option<&str>| {
        token
            .into_iter()
            .fold(
                server.client.put(server.url("result")).body(whole.clone()),
                RequestBuilder::bearer_auth,
            )
            .send()
            .map(|answer| answer.status())
    };

    assert_eq!(put(None)?, StatusCode::FORBIDDEN);
    assert_eq!(put(Some("another"))?, StatusCode::UNAUTHORIZED);
    assert_eq!(stored(folder.path())?, 0);
    assert_eq!(put(Some(TOKEN))?, StatusCode::OK);
    let read = server.client.get(server.url("result")).send()?;
    assert_eq!(
        content(&read.error_for_status()?.bytes()?)?,
        content(&whole)?
    );
    Ok(())
}

#[test]
fn repeated_result_is_answered_as_held_once_its_client_has_sent_it_whole() -> Outcome {
    let folder = TempDir::new()?;
    let server = Server::over(folder.path())?;
    let whole = packed([("file", &*noise("file", 64 * LARGE))])?;

    let mut answers = thread::scope(|scope| {
        [(); 2]
            .map(|()| scope.spawn(|| server.put("result", whole.clone())))
            .into_iter()
            .map(|client| {
                client
                    .join()
                    .map_err(|_| "client panicked")?
                    .map_err(Into::into)
            })
            .collect::<Outcome<Vec<_>>>()
    })?;
    answers.sort_unstable();
    assert_eq!(answers, [StatusCode::OK, StatusCode::CONFLICT]);
    assert_eq!(server.put("result", whole.clone())?, StatusCode::CONFLICT);
    assert_eq!(server.get("result")?, Some(content(&whole)?));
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
            let archive = packed([("library", &*shared), ("own", &noise(&hash, LARGE))])?;
            Ok((hash, archive))
        })
        .collect::<io::Result<Vec<_>>>()?;
    let ((read, first), later) = results.split_first().ok_or("no result")?;

    assert_eq!(server.put(read, first.clone())?, StatusCode::OK);
    for (hash, archive) in later {
        assert_eq!(server.put(hash, archive.clone())?, StatusCode::OK, "{hash}");
        assert_eq!(server.get(read)?, Some(content(first)?), "after {hash}");
    }
    let whole = later
        .iter()
        .map(|(hash, archive)| {
            let sent = content(archive)?;
            Ok(server.get(hash)?.map(|held| held == sent))
        })
        .collect::<Outcome<Vec<_>>>()?;
    assert!(whole.is_sorted(), "{whole:?}");
    assert!(!whole.contains(&Some(false)), "{whole:?}");
    assert_eq!(
        [whole.first(), whole.last()],
        [Some(&None), Some(&Some(true))]
    );
    Ok(())
}
