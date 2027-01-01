// A Mac's sh, for a test environment's `/bin/sh`: Docs/process-and-sandbox.md,
// "A Mac's shell".
//
// `WSU_VIRTUAL_EXECUTABLES` lets a test environment map `/bin/sh` to a POSIX
// shell for Windows, such as Git's. That shell numbers its processes itself
// (MSYS), with small numbers that Windows also uses for its own, and its
// `kill` takes its own numbers only. On a Mac there is one numbering. So a
// script that is given the number of a process by whoever started it, and
// ends that process, ends whatever process of any other MSYS program on the
// machine happens to have that number: the user's own terminal, if it comes
// to that.
//
// The shell takes functions from its environment (bash: `export -f`). It is
// given one called `kill`, which leaves everything to the shell's own `kill`
// but a number that is none of the shell's process tree: that fails as it
// does on a Mac for a process that is not there.
//
// And a script may hold paths of the app's, `cat '/C:/Users/me/x'`, which the
// shell cannot open. The text of a `-c` loses their first slash as every
// argument does; a script that is given as a file is read the same way.

import WSUDarwin

enum MacShell {
    /// Whether a program a Mac path was mapped to is a shell that takes
    /// functions from its environment: `sh.exe` or `bash.exe`. One that does
    /// not ignores the variable.
    static func isShell(_ program: String) -> Bool {
        let name = (program.parts(separatedWhere: { $0 == "\\" || $0 == "/" }).last ?? program).lowercased()
        return name.isSame(as: "sh.exe") || name.isSame(as: "bash.exe")
    }

    /// The child's environment with the function in it.
    static func environment(_ environment: [String: String]) -> [String: String] {
        var result = environment.filter { $0.key.caseInsensitiveCompare(variable) != .orderedSame }
        result[variable] = kill
        return result
    }

    /// A shell's arguments, in the form a Windows program takes: if they name
    /// a script that holds a path in a Mac app's form, the shell reads it
    /// with the first slash of each taken off (`_wsuWin32Text`'s rule, as for
    /// the text of a `-c`). `$0` and the script's own arguments are as they
    /// would be, but that `$0` has a Mac's slashes, by which scripts take it
    /// apart. `contents` gives the text of a file.
    static func arguments(_ arguments: [String], contents: (String) -> String?) -> [String] {
        // The options that take no value and leave the script a file.
        let plain = Set("abefhkmnptuvxBCEHPT".unicodeScalars)
        guard let index = arguments.firstIndex(where: { argument in
            let letters = argument.unicodeScalars.dropFirst()
            return !(argument.begins(with: "-") || argument.begins(with: "+")) || letters.isEmpty || !letters.allSatisfy(plain.contains)
        }), !arguments[index].begins(with: "-"), !arguments[index].begins(with: "+"),
            let text = contents(arguments[index])
        else { return arguments }
        var arguments = arguments
        arguments[index] = arguments[index].replacingOccurrences(of: "\\", with: "/")
        if _wsuWin32Text(text).isSame(as: text) { return arguments }
        return arguments[..<index] + ["-c", script] + arguments[index...]
    }

    /// What the shell runs for such a script. On its second line, the
    /// script's lines have the numbers they have in the file, in `LINENO` and
    /// in what the shell says of an error.
    static let script = #"""

eval "$(/usr/bin/sed -E 's#(^|[[:space:]"'\''=,(\[{:])([\]?/)([A-Za-z]):([\]?/|[\])#\1\3:\4#g' < "$0" || echo exit 127)"
"""#

    /// The name bash gives an exported function called `kill`.
    static let variable = "BASH_FUNC_kill%%"

    /// The function. A session, which a shell that a Windows program starts
    /// is the leader of, is what the shell knows its process tree by: what it
    /// starts is in its session, and stays in it when its parent has gone.
    /// It runs no program, and holds under `set -e`, `set -u` and `set -f`.
    static let kill = #"""
() {
    local first=${1-} target number session owner process failed=1
    local -a options=()
    case $first in
        '' | -l* | -L*) builtin kill "$@"; return ;;
        --) shift ;;
        -s | -n) options=("$first" "${2-}"); shift; if [[ $# != 0 ]]; then shift; fi ;;
        -*) options=("$first"); shift ;;
    esac
    if [[ $first != -- && ${1-} == -- ]]; then shift; fi
    if [[ $# == 0 ]]; then builtin kill ${options[@]+"${options[@]}"}; return; fi
    { read -r session < "/proc/$$/sid"; } 2> /dev/null || session=none
    for target; do
        number=${target#-}
        owner=
        if [[ $number == *[!0-9]* || -z $number || $number == 0 ]]; then
            owner=$session
        elif [[ $target != -* ]]; then
            { read -r owner < "/proc/$number/sid"; } 2> /dev/null || owner=
        else
            for process in "/proc/$number" /proc/[0-9]*; do
                { read -r owner < "$process/pgid"; } 2> /dev/null || owner=
                if [[ $owner == "$number" ]] && { read -r owner < "$process/sid"; } 2> /dev/null; then break; fi
                owner=
            done
        fi
        if [[ $owner == "$session" ]]; then
            builtin kill ${options[@]+"${options[@]}"} -- "$target" && failed=0
        else
            printf '%s: kill: (%s) - No such process\n' "$0" "$target" >&2
        fi
    done
    return $failed
}
"""#
}
