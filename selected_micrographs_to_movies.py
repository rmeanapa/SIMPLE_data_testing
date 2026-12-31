#!/usr/bin/env python3
"""Map select_micrographs' integrated-micrograph list to raw EER movies."""

import argparse
import pathlib
import sys


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("micrographs", type=pathlib.Path)
    parser.add_argument("movie_dir", type=pathlib.Path)
    parser.add_argument("--count", type=int, default=100)
    args = parser.parse_args()

    micrographs = [line.strip() for line in args.micrographs.read_text().splitlines()]
    if len(micrographs) != args.count or len(set(micrographs)) != args.count:
        parser.error("expected exactly {} unique micrographs".format(args.count))
    if not args.movie_dir.is_dir():
        parser.error("movie directory does not exist: {}".format(args.movie_dir))

    movies = []
    for micrograph in micrographs:
        path = pathlib.Path(micrograph)
        if not path.is_absolute() or not path.name.endswith("_intg.mrc"):
            parser.error("expected an absolute EER integrated-micrograph path: {}".format(path))
        movie = (args.movie_dir / (path.name[:-len("_intg.mrc")] + ".eer")).resolve()
        if not movie.is_file():
            parser.error("selected micrograph has no matching raw movie: {}".format(movie))
        movies.append(str(movie))
    if len(set(movies)) != args.count:
        parser.error("selected micrographs do not map to unique raw movies")
    sys.stdout.write("\n".join(movies) + "\n")


if __name__ == "__main__":
    main()
