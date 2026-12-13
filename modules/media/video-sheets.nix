{ pythonFor, ... }:
{
  flake.modules.homeManager.media =
    {
      pkgFor,
      pkgs,
      lib,
      ...
    }:
    {

      # --- [PACKAGES] -------------------------------------------------------------------

      home.packages = [
        (pkgs.writeTextFile {
          name = "video-sheets";
          destination = "/bin/video-sheets";
          executable = true;
          text = ''
            #!${lib.getExe (pythonFor pkgs)}
            """Sample a video and publish scene-change contact sheets."""

            from argparse import ArgumentParser
            from collections.abc import Iterable, Iterator
            from contextlib import ExitStack
            from fcntl import flock, LOCK_EX
            from itertools import accumulate, batched, chain, pairwise, starmap
            import os
            from pathlib import Path
            import re
            from shutil import rmtree
            from subprocess import CalledProcessError, run
            from sys import stdout
            from tempfile import mkdtemp

            # --- [CONSTANTS] -----------------------------------------------------------

            DIRECTORIES = ("all", "keep", "sheets")
            SCORES = "scores.txt"
            PREFIX = ".video-sheets."
            CURRENT = ".video-sheets-current"
            SCORE = re.compile(r"frame:(\d+) +pts: *(-?\d+) +pts_time:[^\n]+\nlavfi\.scene_score=(\S+)\n")
            FFMPEG = ("${lib.getExe (pkgFor "ffmpeg-full")}", "-nostdin", "-v", "error", "-abort_on", "empty_output")

            # --- [OPERATIONS] ----------------------------------------------------------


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
                candidates = (
                    (*sample, following is None)
                    for sample, following in pairwise(chain(samples, (None,))) if sample is not None
                )
                latest = accumulate(candidates, keep, initial=(-floor, 0))
                return (
                    (frame, f"{seconds // 3600:02d}_{seconds // 60 % 60:02d}_{seconds % 60:02d}")
                    for (previous, _), (frame, seconds) in pairwise(latest) if frame != previous
                )


            def _render(video: Path, work: Path, *, threshold: float, gap: int, floor: int) -> tuple[int, int]:
                all_frames, keep, sheets = (work / name for name in DIRECTORIES)
                for directory in (all_frames, keep, sheets):
                    directory.mkdir()
                run((*FFMPEG, "-i", video, "-map", "0:V:0", "-vf",
                     f"fps=1,select='gte(scene,0)',metadata=print:key=lavfi.scene_score:file={SCORES}",
                     "-fps_mode", "passthrough", "-start_number", "0", "-q:v", "2", all_frames / "%05d.jpg"),
                    cwd=work, check=True)

                playlist = work / "frames.ffconcat"
                kept = 0
                with (work / SCORES).open(encoding="ascii") as scores, playlist.open("w", encoding="ascii") as concat:
                    concat.write("ffconcat version 1.0\n")
                    for kept, (frame, label) in enumerate(_selection(scores, threshold=threshold, gap=gap, floor=floor), 1):
                        path = keep / f"{label}.jpg"
                        path.hardlink_to(all_frames / f"{frame:05d}.jpg")
                        concat.write(f"file {path.relative_to(work).as_posix()}\nfile_packet_meta label {label}\n")
                run((*FFMPEG, "-i", playlist, "-start_number", "0", "-q:v", "2", "-vf",
                     ("scale=960:-1:reset_sar=1,format=yuv444p,pad=iw:ih+29:color=white,"
                      r"drawtext=text='%{metadata\:label}':fontsize=22:x=(w-tw)/2:y=h-(29+th)/2,"
                      "tile=2x2:margin=4:padding=8:color=white"), sheets / "sheet_%03d.jpg"),
                    cwd=work, check=True)
                playlist.unlink()
                return kept, sum(1 for _ in sheets.iterdir())


            def _publish(video: Path, output: Path, *, threshold: float, gap: int, floor: int) -> tuple[int, int]:
                current = output / CURRENT
                previous = current.readlink() if current.exists(follow_symlinks=False) else None
                if previous is not None and (
                    previous.parent != Path() or not previous.name.startswith(PREFIX) or not (output / previous).is_dir(follow_symlinks=False)
                ):
                    raise ValueError(f"invalid generation link: {current}")

                aliases = {output / name: Path(CURRENT, name) for name in (*DIRECTORIES, SCORES)}
                ancestors = {(st.st_dev, st.st_ino) for path in (video, *video.parents) for st in (path.stat(),)}
                if any((st.st_dev, st.st_ino) in ancestors for path in (*aliases, current) if path.exists() for st in (path.stat(),)):
                    raise ValueError(f"input video lies in generated output paths: {video}")

                pending = {path: target for path, target in aliases.items() if not (path.is_symlink() and path.readlink() == target)}
                originals = {path for path in pending if path.exists(follow_symlinks=False)}
                for path in originals:
                    expected = path.is_file if path.name == SCORES else path.is_dir
                    if previous is not None or not expected(follow_symlinks=False):
                        raise FileExistsError(f"conflicting output path: {path}")

                with ExitStack() as rollback:
                    work = Path(mkdtemp(prefix=PREFIX, dir=output))
                    rollback.callback(rmtree, work)
                    counts = _render(video, work, threshold=threshold, gap=gap, floor=floor)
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


            # --- [COMPOSITION] ---------------------------------------------------------

            parser = ArgumentParser(description="Create scene-change contact sheets from a video.")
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
                with ExitStack() as lock:
                    fd = os.open(output, os.O_DIRECTORY)
                    lock.callback(os.close, fd)
                    flock(fd, LOCK_EX)
                    kept, sheets = _publish(video, output, threshold=args.threshold, gap=args.gap, floor=args.floor)
                stdout.write(f"{kept} frames kept, {sheets} sheets\n")
            except CalledProcessError as failure:
                parser.exit(failure.returncode if failure.returncode > 0 else 128 - failure.returncode)
            except (OSError, ValueError) as failure:
                parser.exit(1, f"{parser.prog}: {failure}\n")
          '';
        })
      ];
    };
}
