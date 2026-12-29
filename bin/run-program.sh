#!/usr/bin/env bash

# Synopsis:
# Run the program that bin/build-program.sh built in a folder, once.

# Arguments:
# $1: path to the folder that holds the program

# Environment:
# INTEROP_CALLS and INTEROP_REPLIES are the paths of two named pipes, set by the caller.
# The program inherits them, and its library uses them to talk to the caller.

# Output:
# The program's output, error output and exit code.

# Example:
# INTEROP_CALLS=/tmp/calls INTEROP_REPLIES=/tmp/replies ./bin/run-program.sh path/to/program/folder/

if [[ -z "$1" ]]; then
    echo "usage: ./bin/run-program.sh path/to/program/folder/" >&2
    exit 1
fi

# The program inherits this open end of the calls pipe, so a caller that reads
# the pipe until it closes also reads the program's calls.
if [ -n "${INTEROP_CALLS:-}" ]; then
    exec 9> "${INTEROP_CALLS}"
    features='tests.results_per_test\ttests.task_ids\tprograms.stdout\tprograms.stdout_per_line'
    # bin/build-program.sh leaves the plain program when the hooked copy doesn't build.
    [[ -e "$1/.worlds/hooked" ]] || features=${features/\\tprograms.stdout_per_line/}
    printf '@launched\t%b\n' "${features}" >&9
fi

cd "$1" || exit 1

if [[ ! -x program ]]; then
    echo "There is no built program in $1. Run bin/build-program.sh first." >&2
    exit 1
fi

exec ./program
