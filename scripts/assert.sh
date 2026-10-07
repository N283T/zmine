# Assertion helper sourced by the bash test scripts in this directory.
#
# errexit alone does not make every assertion fatal. bash before 4.1 (macOS
# ships 3.2 as /bin/bash) keeps running after a failing [[ ]] or (( ))
# compound command, and no bash version exits on a negated pipeline (`! cmd`).
# Assertions of those forms must therefore end in `|| fail`.

assert_script=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/${0##*/}
if [[ ! -r $assert_script ]]; then
    printf '%s: cannot read %s to check its assertions\n' "${0##*/}" "$assert_script" >&2
    exit 1
fi

fail() {
    local line=${BASH_LINENO[0]}
    printf '%s:%s: assertion failed: %s\n' "${0##*/}" "$line" \
        "$(sed -n "${line}s/^[[:space:]]*//p" "$assert_script")" >&2
    exit 1
}

# Refuse to run a script that contains an unguarded assertion, so that a new
# one cannot silently become a no-op on an older interpreter.
if unguarded=$(grep -nE '^[[:space:]]*(\[\[|\(\(|! )' "$assert_script" |
    grep -vE '\|\| fail$'); then
    printf '%s: these assertions must end in "|| fail":\n%s\n' "${0##*/}" "$unguarded" >&2
    exit 1
fi
