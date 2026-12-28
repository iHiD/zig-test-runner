#!/usr/bin/env bash

# Synopsis:
# Test bin/build-program.sh and bin/run-program.sh by building and running the
# programs in program-tests/ with a stand-in for the caller on the other end
# of the two named pipes.

# Output:
# Outputs what differs from the expected calls, output and exit codes.

# Example:
# ./bin/run-program-tests.sh

exit_code=0
# The user in the container can't write to program-tests/, and /tmp may not
# allow a file in it to be run, so the programs are built in the home folder.
work_dir=$(mktemp -d "${HOME}/program-tests.XXXXXX")
cp -r program-tests/* "${work_dir}"

# Runs a built program, records each line it sends, and answers each one with the given reply.
# $1: program folder, $2: reply to each call
run_program() {
    rm -f "${work_dir}/calls" "${work_dir}/replies"
    mkfifo "${work_dir}/calls" "${work_dir}/replies"
    : > "${work_dir}/received"

    INTEROP_CALLS="${work_dir}/calls" INTEROP_REPLIES="${work_dir}/replies" \
        bin/run-program.sh "${work_dir}/$1" > "${work_dir}/output" 2>&1 &
    program=$!

    # A program that never opens the pipes would leave these opens waiting, so they run in the background.
    # The replies pipe is opened for reading too, so the open doesn't wait for the program to open it:
    # a program can send events before it opens that pipe.
    (
        exec 3< "${work_dir}/calls" 4<> "${work_dir}/replies"
        while IFS= read -r call <&3; do
            echo "${call}" >> "${work_dir}/received"
            case "${call}" in @*) continue ;; esac
            case "${call}" in
                program_started*) printf 'ok\n' >&4 ;;
                *) printf '%b\n' "$2" >&4 ;;
            esac
        done
    ) &
    caller=$!

    wait "${program}"
    program_exit_code=$?
    kill "${caller}" 2> /dev/null
    wait "${caller}" 2> /dev/null
}

check() {
    if [[ "$2" != "$3" ]]; then
        echo "$1: expected '$3', got '$2'"
        exit_code=1
    fi
}

echo "maze: building"
bin/build-program.sh "${work_dir}/maze" > "${work_dir}/build" 2>&1
check "maze: build's exit code" "$?" 0
check "maze: build's output" "$(cat "${work_dir}/build")" ""

echo "maze: comparing the calls to expected_calls.txt"
run_program maze 'ok\ttrue'
diff "${work_dir}/received" program-tests/maze/expected_calls.txt || exit_code=1
check "maze: exit code" "${program_exit_code}" 0
check "maze: output" "$(cat "${work_dir}/output")" ""

echo "maze: a failed call stops the program"
run_program maze 'error\tYou walked into a wall'
check "maze, failed call: calls" "$(tr '\n\t' ', ' < "${work_dir}/received")" "@launched tests.results_per_test tests.task_ids programs.stdout programs.stdout_per_line,program_started 0,move 5,"
check "maze, failed call: exit code" "${program_exit_code}" 1

echo "maze: a done reply ends the program"
run_program maze 'done'
check "maze, done: calls" "$(tr '\n\t' ', ' < "${work_dir}/received")" "@launched tests.results_per_test tests.task_ids programs.stdout programs.stdout_per_line,program_started 0,move 5,"
check "maze, done: exit code" "${program_exit_code}" 0

echo "prints: each print comes with the line of main.zig that made it"
bin/build-program.sh "${work_dir}/prints" > "${work_dir}/build" 2>&1
check "prints: build's exit code" "$?" 0
run_program prints 'ok\ttrue'
diff "${work_dir}/received" program-tests/prints/expected_calls.txt || exit_code=1
check "prints: output" "$(cat "${work_dir}/output")" ""

echo "prints-panic: a panic's report stays on stderr"
bin/build-program.sh "${work_dir}/prints-panic" > "${work_dir}/build" 2>&1
run_program prints-panic 'ok'
check "prints-panic: exit code" "${program_exit_code}" 134
check "prints-panic: calls" "$(tr '\n\t' ', ' < "${work_dir}/received")" "@launched tests.results_per_test tests.task_ids programs.stdout programs.stdout_per_line,@stdout_written 5 before,"
grep -q "panic: index out of bounds" "${work_dir}/output" || {
    echo "prints-panic: the output has no panic"
    exit_code=1
}

echo "does-not-compile: the compiler's error and exit code come back"
bin/build-program.sh "${work_dir}/does-not-compile" > "${work_dir}/build" 2>&1
check "does-not-compile: build's exit code" "$?" 1
grep -q "^main.zig:2:" "${work_dir}/build" || {
    echo "does-not-compile: the output has no compile error for line 2"
    cat "${work_dir}/build"
    exit_code=1
}

echo "does-not-compile: a folder with no built program doesn't run"
run_program does-not-compile 'ok'
check "does-not-compile: exit code" "${program_exit_code}" 1

rm -r "${work_dir}"
exit ${exit_code}
