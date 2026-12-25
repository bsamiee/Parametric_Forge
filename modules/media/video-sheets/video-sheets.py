# /// script
# [tool.ty.environment]
# python-platform = "darwin"
# ///
"""Sample a video and publish scene-change contact sheets."""

from argparse import ArgumentParser
from collections.abc import Iterable, Iterator
from contextlib import ExitStack
from itertools import accumulate, batched, chain, pairwise, starmap
from pathlib import Path
import re
from shutil import rmtree
from subprocess import CalledProcessError, run
import sys
from tempfile import mkdtemp

# --- [CONSTANTS] ------------------------------------------------------------------------

DIRECTORIES = ("all", "keep", "sheets")
SCORES = "scores.txt"
PREFIX = ".video-sheets."
CURRENT = ".video-sheets-current"
SCORE = re.compile(r"frame:(\d+) +pts: *(-?\d+) +pts_time:[^\n]+\nlavfi\.scene_score=(\S+)\n")
FFMPEG_FLAGS = ("-nostdin", "-v", "error", "-abort_on", "empty_output")

# --- [OPERATIONS] -----------------------------------------------------------------------


def _sample(frame: int, lines: tuple[str, ...], /) -> tuple[int, int, float]:
    if (match := SCORE.fullmatch("".join(lines))) is None or int(match[1]) != frame:
        raise ValueError(f"invalid FFmpeg scene score record for frame {frame}")
    return frame, int(match[2]), float(match[3])


def _selection(scores: Iterable[str], *, threshold: float, gap: int, floor: int) -> Iterator[tuple[int, str]]:
    def keep(previous: tuple[int, int], entry: tuple[int, int, float, bool], /) -> tuple[int, int]:
        frame, seconds, score, last = entry
        distance = frame - previous[0]
        return (frame, seconds) if last or distance >= floor or (distance >= gap and score > threshold) else previous

    samples = starmap(_sample, enumerate(batched(scores, 2, strict=True)))
    candidates = ((*sample, following is None) for sample, following in pairwise(chain(samples, (None,))) if sample is not None)
    latest = accumulate(candidates, keep, initial=(-floor, 0))
    return ((frame, f"{seconds // 3600:02d}_{seconds // 60 % 60:02d}_{seconds % 60:02d}") for (previous, _), (frame, seconds) in pairwise(latest) if frame != previous)


def _render(ffmpeg: tuple[str, ...], video: Path, work: Path, /, *, threshold: float, gap: int, floor: int) -> tuple[int, int]:
    all_frames, keep, sheets = (work / name for name in DIRECTORIES)
    for directory in (all_frames, keep, sheets):
        directory.mkdir()
    run(
        (
            *ffmpeg,
            "-i",
            video,
            "-map",
            "0:V:0",
            "-vf",
            f"fps=1,select='gte(scene,0)',metadata=print:key=lavfi.scene_score:file={SCORES}",
            "-fps_mode",
            "passthrough",
            "-start_number",
            "0",
            "-q:v",
            "2",
            all_frames / "%05d.jpg",
        ),
        cwd=work,
        check=True,
    )
    playlist = work / "frames.ffconcat"
    with (work / SCORES).open(encoding="ascii") as scores:
        labels = tuple(_selection(scores, threshold=threshold, gap=gap, floor=floor))
    kept = tuple((keep / f"{label}.jpg", all_frames / f"{frame:05d}.jpg", label) for frame, label in labels)
    for path, source, _ in kept:
        path.hardlink_to(source)
    playlist.write_text("ffconcat version 1.0\n" + "".join(f"file {path.relative_to(work).as_posix()}\nfile_packet_meta label {label}\n" for path, _, label in kept), encoding="ascii")
    run(
        (
            *ffmpeg,
            "-i",
            playlist,
            "-start_number",
            "0",
            "-q:v",
            "2",
            "-vf",
            (
                "scale=960:-1:reset_sar=1,format=yuv444p,pad=iw:ih+29:color=white,"
                r"drawtext=text='%{metadata\:label}':fontsize=22:x=(w-tw)/2:y=h-(29+th)/2,"
                "tile=2x2:margin=4:padding=8:color=white"
            ),
            sheets / "sheet_%03d.jpg",
        ),
        cwd=work,
        check=True,
    )
    playlist.unlink()
    return len(kept), sum(1 for _ in sheets.iterdir())


def _publish(ffmpeg: tuple[str, ...], video: Path, output: Path, /, *, threshold: float, gap: int, floor: int) -> tuple[int, int]:
    """Render into a folder of its own, then switch the output's links to it and remove the generation before it.

    Runs on one output folder can overlap while they render. Two that switch in the same instant can fail the later one or leave one unused generation.

    Returns:
        Counts of kept frames and of sheets.

    Raises:
        ValueError: The video lies inside the output's own paths, or the output's generation link names no generation.
        FileExistsError: An output path holds something other than a generation's link.
    """
    current = output / CURRENT
    aliases = {output / name: Path(CURRENT, name) for name in (*DIRECTORIES, SCORES)}
    ancestors = {(st.st_dev, st.st_ino) for path in (video, *video.parents) for st in (path.stat(),)}
    if any((st.st_dev, st.st_ino) in ancestors for path in (*aliases, current) if path.exists() for st in (path.stat(),)):
        raise ValueError(f"input video lies in generated output paths: {video}")

    with ExitStack() as rollback:
        work = Path(mkdtemp(prefix=PREFIX, dir=output))
        rollback.callback(rmtree, work)
        counts = _render(ffmpeg, video, work, threshold=threshold, gap=gap, floor=floor)
        previous = current.readlink() if current.exists(follow_symlinks=False) else None
        if previous is not None and (previous.parent != Path() or not previous.name.startswith(PREFIX) or not (output / previous).is_dir(follow_symlinks=False)):
            raise ValueError(f"invalid generation link: {current}")
        pending = {path: target for path, target in aliases.items() if not (path.is_symlink() and path.readlink() == target)}
        originals = {path for path in pending if path.exists(follow_symlinks=False)}
        conflicts = tuple(path for path in originals if previous is not None or not (path.is_file if path.name == SCORES else path.is_dir)(follow_symlinks=False))
        if conflicts:
            raise FileExistsError(f"conflicting output path: {conflicts[0]}")
        backup = work / ".previous"
        if originals:
            backup.mkdir()
        for path, target in pending.items():
            if path in originals:
                rollback.callback(path.rename(backup / path.name).rename, path)
            path.symlink_to(target)
            rollback.callback(path.unlink)
        switch = work / ".publish"
        switch.symlink_to(work.name)
        switch.replace(current)
        rollback.pop_all()
    if originals:
        rmtree(backup)
    if previous is not None:
        rmtree(output / previous)
    return counts


# --- [COMPOSITION] ----------------------------------------------------------------------


def main() -> None:
    """Parse arguments, then publish one sheet generation."""
    parser = ArgumentParser(description="Create scene-change contact sheets from a video.")
    parser.add_argument("--ffmpeg", default="@ffmpeg@", help="FFmpeg executable.")
    parser.add_argument("video", type=Path)
    parser.add_argument("directory", type=Path)
    parser.add_argument("threshold", nargs="?", type=float, default=0.01, help="Minimum scene score for a cut (default: %(default)s).")
    parser.add_argument("gap", nargs="?", type=int, default=3, help="Minimum seconds between score-based cuts (default: %(default)s).")
    parser.add_argument("floor", nargs="?", type=int, default=15, help="Maximum seconds between kept frames (default: %(default)s).")
    args = parser.parse_args()
    if not (0 <= args.threshold <= 1 and args.gap > 0 and args.floor > 0):
        parser.error("threshold in [0, 1], gap and floor positive integers")
    try:
        video, output = args.video.resolve(strict=True), args.directory.resolve()
        output.mkdir(parents=True, exist_ok=True)
        kept, sheets = _publish((args.ffmpeg, *FFMPEG_FLAGS), video, output, threshold=args.threshold, gap=args.gap, floor=args.floor)
        sys.stdout.write(f"{kept} frames kept, {sheets} sheets\n")
    except CalledProcessError as failure:
        parser.exit(failure.returncode if failure.returncode > 0 else 128 - failure.returncode)
    except (OSError, ValueError) as failure:
        parser.exit(1, f"{parser.prog}: {failure}\n")


main()
