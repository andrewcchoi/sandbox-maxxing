#!/usr/bin/env bash
#
# PreToolUse hook for Docker command safety checks.
# Asks before destructive commands, privileged containers, and stop/restart/pause.
#
# Matching is token-based, not a loose regex over the whole command line:
#   0. Text that is data, not shell, is dropped first: heredoc bodies (unless
#      the heredoc feeds a shell such as `bash <<EOF` or `| sh`), and the
#      quoted code passed to a non-shell interpreter (`python -c "..."`,
#      `node -e '...'`). Writing a file or test fixture that merely mentions
#      `docker rm` therefore never prompts.
#   1. One awk pass (tokenize_shell) splits the command into simple
#      commands on ; & | ( ) && || and newlines, so `docker logs x | tail;
#      rm -f out` never ties the trailing `rm` to docker. Quoted strings
#      stay one argument, and their text is also checked as code of its
#      own, so `sh -c "docker rm x"` is still inspected. A $(...), backtick
#      span, <(...) or ${...} with an operator becomes an opaque placeholder
#      inside its argument, so `docker run --user $(id -u) -v /:/h img` is
#      read as one command; the substitution's contents are checked as
#      commands of their own. Redirections and comments are dropped.
#   2. Literal values are followed in order (#398): NAME=value, export
#      NAME=value and cd /absolute/path in top-level statements. A source
#      that can't be resolved for certain asks, with its own message.
#   3. In each segment, every `docker` / `docker-compose` token starts a parse:
#      global options (with their values) are skipped, management groups
#      (container, image, compose, ...) are stepped over, and only the
#      resulting subcommand is classified. `docker run --rm img` is therefore
#      a `run`, not an `rm`, and `docker exec c rm /tmp/f` is an `exec`.
#   4. run/create/exec flags are read only up to the image / container /
#      service name; what follows is the container's own command line, so
#      `docker exec app pytest -v` is not a volume mount. An unresolvable
#      expansion there or as the subcommand ($c, "$IMAGE", $(...)) may be
#      empty or a flag: options after it are still read, and it asks only if
#      one is dangerous or its own text names one. `docker run $FLAGS img`
#      passes (accepted limit).
#
# Like any static check over command text, this can be routed around with
# eval-built strings, aliases, or scripts. It is a guard against accidents,
# not a security boundary.
#
# Note: Using 'set -uo pipefail' (not -e) to allow graceful handling of jq failures
# If jq fails on malformed JSON, we exit 0 (allow) per fail-open security model
set -uo pipefail

# Validate jq is available
if ! command -v jq >/dev/null 2>&1; then
    echo "Error: jq is required but not installed" >&2
    exit 0
fi

# Read JSON from stdin with size limit (1MB max to prevent DoS)
INPUT=$(head -c 1048576)

# Extract command using jq (fail-open: allow command if jq fails)
COMMAND=$(echo "$INPUT" | jq -r '.tool_input.command // ""' 2>/dev/null) || {
    # jq failed (malformed JSON) - allow command per fail-open security model
    exit 0
}

# Exit early if no command
[ -z "$COMMAND" ] && exit 0

# Working directory the command will run in (for relative mount sources)
HOOK_CWD=$(echo "$INPUT" | jq -r '.cwd // empty' 2>/dev/null) || HOOK_CWD=""
[ -n "$HOOK_CWD" ] || HOOK_CWD="$PWD"

# Fast path: nothing docker-related at all (ignoring quotes/backslashes,
# so d\ocker and d"o"cker still get parsed)
printf '%s' "$COMMAND" | tr -d "\\\\\"'" | grep -qi 'docker' || exit 0

# Lowercase without bash-4 ${var,,} (macOS ships bash 3.2). Forks: use sparingly.
lc() { printf '%s' "$1" | LC_ALL=C tr '[:upper:]' '[:lower:]'; }

# Drop heredoc bodies that are data. A body is kept when the line that opens
# it runs a shell (bash <<EOF, cat <<EOF | sh, ssh host <<EOF), and, for an
# unquoted delimiter, any body line containing $( or a backtick is kept
# because the shell expands it. `<<` inside quotes and `<<<` are ignored.
# POSIX awk only (macOS ships BWK awk).
strip_heredocs() {
    awk '
    # 1 = the line runs a shell, 2 = one that runs on another host, as
    # another user or in a container (ssh, su, docker exec ...), 0 = neither.
    function runs_shell(l,   s, n, i, a, w, r, f) {
        s = l; gsub(/[;&|()]/, " ", s); n = split(s, a, /[ \t]+/); r = 0; f = 0
        for (i = 1; i <= n; i++) {
            w = a[i]; gsub(/["\047]/, "", w); sub(/^.*\//, "", w); w = tolower(w)
            if (w ~ /^(sh|bash|zsh|dash|ksh|ash|ssh|eval|source|su)$/) r = 1
            if (w ~ /^(ssh|su|runuser|machinectl|pkexec|kubectl|docker|podman|nerdctl|chroot|nsenter|unshare)$/) f = 1
        }
        return r ? r + f : 0
    }
    # Queue the delimiters of every unquoted << on line l.
    function scan(l,   n, i, c, q, rest, d, w, quoted, k) {
        k = runs_shell(l); n = length(l); q = ""
        for (i = 1; i <= n; i++) {
            c = substr(l, i, 1)
            if (q != "") { if (c == "\\" && q == "\"") i++; else if (c == q) q = ""; continue }
            if (c == "\\") { i++; continue }
            if (c == "\"" || c == "\047") { q = c; continue }
            if (substr(l, i, 2) != "<<") continue
            if (substr(l, i + 2, 1) == "<") { i += 2; continue }
            rest = substr(l, i + 2); d = 0
            if (substr(rest, 1, 1) == "-") { d = 1; rest = substr(rest, 2) }
            sub(/^[ \t]*/, "", rest)
            if (!match(rest, /^["\047\\]?[A-Za-z_][A-Za-z0-9_]*/)) continue
            w = substr(rest, 1, RLENGTH); quoted = (w ~ /^["\047\\]/)
            gsub(/["\047\\]/, "", w)
            nq++; delim[nq] = w; dash[nq] = d; keep[nq] = k; quo[nq] = quoted
            i += 1 + RLENGTH
        }
    }
    # Kept body lines are wrapped in marker lines (\034H1 = runs in a
    # child shell, \034H2 = in a shell elsewhere (ssh, su, docker exec),
    # \034H0 = data with substitutions, \034HE = end) so the
    # tokenizer reads them as nested code, not statements of this shell.
    BEGIN { nq = 0; qi = 1; inb = 0 }
    {
        if (qi <= nq) {
            if (!inb) { print "\034H" keep[qi]; inb = 1 }
            t = $0; if (dash[qi]) sub(/^\t+/, "", t)
            if (t == delim[qi]) {
                print "\034HE"; inb = 0; qi++
                if (qi > nq) { nq = 0; qi = 1 }
            } else if (keep[qi] || (!quo[qi] && ($0 ~ /\$\(/ || index($0, "`")))) {
                print
            }
            next
        }
        print; scan($0)
    }
    END { if (inb) print "\034HE" }'
}

# Replace the quoted code argument of a non-shell interpreter
# (python -c "...", node -e '...', perl -e, ruby -e, php -r) with "". Shell
# `-c` strings (sh -c "docker rm x") are kept and still inspected.
strip_interp_code() {
    awk '
    function isinterp(w) {
        gsub(/["\047]/, "", w); sub(/^.*\//, "", w); w = tolower(w)
        return w ~ /^(python[0-9.]*|pypy[0-9.]*|node|nodejs|deno|bun|perl|ruby|php|lua|rscript|osascript)$/
    }
    function flush() { if (word != "") { if (isinterp(word)) seen = 1; last = word; word = "" } }
    { buf = buf $0 "\n" }
    END {
        n = length(buf); q = ""; seen = 0; last = ""; word = ""
        for (i = 1; i <= n; i++) {
            c = substr(buf, i, 1)
            if (q != "") {
                if (q == "\"" && c == "\\") { printf "%s", substr(buf, i, 2); word = word "xx"; i++; continue }
                if (c == q) q = ""
                printf "%s", c; word = word c; continue
            }
            if (c == "\\") { printf "%s", substr(buf, i, 2); word = word "xx"; i++; continue }
            if ((c == "\"" || c == "\047") && word == "" && seen && last ~ /^(-c|-e|-E|-r|--eval|--command|-[lnpa]+e)$/) {
                for (j = i + 1; j <= n; j++) {
                    d = substr(buf, j, 1)
                    if (c == "\"" && d == "\\") { j++; continue }
                    if (d == c) break
                }
                printf "\"\""; word = "code"; i = j; continue
            }
            if (c == "\"" || c == "\047") { q = c; printf "%s", c; word = word c; continue }
            if (c == " " || c == "\t") { flush(); printf "%s", c; continue }
            if (c == ";" || c == "&" || c == "|" || c == "(" || c == ")" || c == "\n") {
                flush(); seen = 0; last = ""; printf "%s", c; continue
            }
            printf "%s", c; word = word c
        }
    }'
}

emit_ask() {
    jq -n --arg reason "$1" '{hookSpecificOutput: {hookEventName: "PreToolUse", permissionDecision: "ask", permissionDecisionReason: $reason}}'
}

# docker global options that consume the next token as their value
# (names are lowercased before matching, so -H arrives as -h)
is_global_value_opt() { case "$1" in -c|--context|-h|--host|--config|-l|--log-level|--tlscacert|--tlscert|--tlskey) return 0 ;; esac; return 1; }

# docker compose options that consume the next token as their value
is_compose_value_opt() { case "$1" in -f|--file|-p|--project-name|--project-directory|--env-file|--profile|--ansi|--parallel|--progress) return 0 ;; esac; return 1; }

is_mgmt_group() { case "$1" in container|image|system|volume|network|builder|buildx|context|plugin|swarm|node|service|stack|secret|config|manifest|trust|checkpoint) return 0 ;; esac; return 1; }

# Split shell text into simple-command segments, one POSIX awk pass.
# Output (all fields tab-separated):
#   G <taint> <case-in-substitution>      first line, global flags
#   P <n> <text>                          original text of placeholder $[n]
#   U <name>                              from here on, <name> is unknown
#   W                                     from here on, the cwd is unknown
#   S <kind> <list> <pos> <chain> <sq> <mut> <foreign>, then a line of tokens and a
#     line of the same tokens lowercased. kind C = top-level command that
#     runs in this shell, N = nested (subshell, substitution, quoted code,
#     pipeline, background). list/pos/chain place it in its and-or list
#     (chain=1: every connector before it in the list is &&). sq=1: code
#     that came from single quotes (sh -c '...'), where this shell's
#     variables don't apply. mut: A assignment-only, C cd, E export,
#     X unset, - none. foreign=1: the code runs on another host, as another
#     user or in a container (ssh, su, sudo -i, docker exec), so its cwd
#     and $HOME are unknown.
# Segments are printed in execution order: a $(...) is printed before the
# command it belongs to. Only segments with a docker token, or a C segment
# that changes a variable or the cwd, are printed.
# A command substitution, backtick span, <(...) or ${...} with an operator
# becomes the opaque placeholder $[n] in its token, so the docker command
# around it is read as a whole; its contents are tokenized on their own as
# nested code. $[0] is a literal (quoted or escaped) dollar sign.
tokenize_shell() {
    awk '
    function isassign(w) { return w ~ /^[A-Za-z_][A-Za-z0-9_]*\+?=/ }
    function addc(c) { TOK = TOK c; HAVE = 1 }
    function flushtok() {
        if (!HAVE) return
        if (DROP) { DROP = 0; TOK = ""; HAVE = 0; return }   # redirection target
        if (TOK == "") TOK = "\"\""
        gsub(/[\t\n]/, " ", TOK)
        SEG = (NT ? SEG "\t" : "") TOK; NT++
        TOK = ""; HAVE = 0
    }
    function newsub(text) {
        NSUB++; gsub(/[\t\n]/, " ", text)
        MAPS = MAPS "P\t" NSUB "\t" text "\n"
        return "$[" NSUB "]"
    }
    # s[i] is the first char after "(". Returns the index of the matching
    # ")" (n + 1 if unbalanced). Quotes, backticks, $(...) inside double
    # quotes and comments are skipped.
    function match_paren(s, i, n,   c, q, d, ws) {
        d = 1; q = ""; ws = 1
        while (i <= n) {
            c = substr(s, i, 1)
            if (q == "\047") { if (c == "\047") q = ""; i++; continue }
            if (q == "\"") {
                if (c == "\\") { i += 2; continue }
                if (c == "\"") q = ""
                else if (c == "`") i = match_bq(s, i + 1, n)
                else if (c == "$" && substr(s, i + 1, 1) == "(") i = match_paren(s, i + 2, n)
                i++; continue
            }
            if (c == "\034") { i = skip_hd(s, i, n) + 1; continue }
            if (c == "\\") { i += 2; ws = 0; continue }
            if (c == "\047" || c == "\"") { q = c; i++; ws = 0; continue }
            if (c == "`") { i = match_bq(s, i + 1, n) + 1; ws = 0; continue }
            if (c == "#" && ws) { while (i <= n && substr(s, i, 1) != "\n") i++; continue }
            if (c == "(") d++
            else if (c == ")") { d--; if (d == 0) return i }
            ws = (c ~ /[ \t\n;&|()]/)
            i++
        }
        return n + 1
    }
    # s[i] is "\034" (heredoc body marker, see strip_heredocs). Returns the
    # index of the last char of the matching end marker.
    function skip_hd(s, i, n,   j) {
        if (substr(s, i + 1, 2) == "HE") return i + 2
        j = index(substr(s, i + 1), "\034HE")
        return j ? i + j + 2 : n
    }
    function match_bq(s, i, n,   c) {
        while (i <= n) {
            c = substr(s, i, 1)
            if (c == "\\") { i += 2; continue }
            if (c == "\034") { i = skip_hd(s, i, n) + 1; continue }
            if (c == "`") return i
            i++
        }
        return n + 1
    }
    # s[i] is the first char after "${"; returns the index of the matching "}".
    function match_brace(s, i, n,   c, q, d) {
        d = 1; q = ""
        while (i <= n) {
            c = substr(s, i, 1)
            if (q == "\047") { if (c == "\047") q = ""; i++; continue }
            if (c == "\\") { i += 2; continue }
            if (c == "\034") { i = skip_hd(s, i, n) + 1; continue }
            if (q == "\"" && c == "\"") { q = ""; i++; continue }
            if (q == "" && (c == "\047" || c == "\"")) { q = c; i++; continue }
            if (c == "`") { i = match_bq(s, i + 1, n) + 1; continue }
            if (c == "$" && substr(s, i + 1, 1) == "(") { i = match_paren(s, i + 2, n) + 1; continue }
            if (c == "$" && substr(s, i + 1, 1) == "{") { d++; i += 2; continue }
            if (c == "}" && q == "") { d--; if (d == 0) return i }
            i++
        }
        return n + 1
    }
    function unbq(x,   out, k, c, m) {
        out = ""; m = length(x)
        for (k = 1; k <= m; k++) {
            c = substr(x, k, 1)
            if (c == "\\" && substr(x, k + 1, 1) ~ /[$`\\]/) { k++; c = substr(x, k, 1) }
            out = out c
        }
        return out
    }
    # s[i] == "$". Sets RT to the token text; returns the last index used.
    function dollar(s, i, n, sq, ph,   c2, j, inner, t) {
        c2 = substr(s, i + 1, 1)
        if (c2 == "(") {
            if (substr(s, i + 2, 1) == "(") TAINT = 1
            j = match_paren(s, i + 2, n)
            inner = substr(s, i + 2, j - i - 2)
            if ((" " inner " ") ~ /[^A-Za-z0-9_]case[^A-Za-z0-9_]/) CASESUB = 1
            t = newsub("$(" inner ")")
            nest(inner, sq, 0, FOREIGN)
            RT = t; return j
        }
        if (c2 == "{") {
            j = match_brace(s, i + 2, n)
            inner = substr(s, i + 2, j - i - 2)
            if (inner ~ /^[A-Za-z_][A-Za-z0-9_]*$/) { RT = "${" inner "}"; return j }
            # = assigns; [..] subscripts and :offset are arithmetic, which
            # can assign through a variable whose value is S=0.
            if (index(inner, "=") || index(inner, "[") || inner ~ /^[^:]*:[^-=?+]/) TAINT = 1
            t = newsub("${" inner "}")
            if (inner ~ /[$`]/) nest(inner, sq, 0, FOREIGN)
            RT = t; return j
        }
        if (c2 == "[" && !ph) TAINT = 1
        RT = "$"; return i
    }
    function bquote(s, i, n, sq,   j, inner, t) {
        j = match_bq(s, i + 1, n)
        inner = substr(s, i + 1, j - i - 1)
        t = newsub("`" inner "`")
        nest(unbq(inner), sq, 0, FOREIGN)
        RT = t; return j
    }
    # Double-quoted string starting after the opening quote at s[i].
    # Its text joins the current token; the string is also tokenized as
    # code of its own (sh -c "...") with substitutions already replaced.
    function dquote(s, i, n, sq, ph,   c, c2, qb) {
        qb = ""; HAVE = 1
        for (; i <= n; i++) {
            c = substr(s, i, 1)
            if (c == "\"") break
            if (c == "\\") {
                c2 = substr(s, i + 1, 1); i++
                if (c2 == "\n") continue
                if (c2 == "$") { addc("$[0]"); qb = qb "$[0]"; continue }
                if (c2 == "\"" || c2 == "\\" || c2 == "`") { addc(c2); qb = qb c2; continue }
                addc("\\" c2); qb = qb "\\" c2; continue
            }
            if (c == "$") { i = dollar(s, i, n, sq, ph); addc(RT); qb = qb RT; continue }
            if (c == "`") { i = bquote(s, i, n, sq); addc(RT); qb = qb RT; continue }
            addc(c); qb = qb c
        }
        nest(qb, sq, 1, FOREIGN || foreign())
        return i
    }
    function emit(kind,   k, d, j, cw, w, base, mut, name, lseg, dyn) {
        NT = split(SEG, TK, "\t")
        d = 0; lseg = ""
        for (k = 1; k <= NT; k++) {
            LT[k] = tolower(TK[k]); lseg = (k > 1 ? lseg "\t" : "") LT[k]
            if (!d) {
                base = LT[k]; sub(/^.*\//, "", base)
                if (base ~ /^docker(-compose)?(\.exe)?$/) d = k
            }
        }
        if (!d) d = NT + 1
        j = 1; while (j < d && isassign(TK[j])) j++
        cw = j; while (cw < d && (LT[cw] == "!" || LT[cw] == "time" || LT[cw] == "-p")) cw++
        mut = "-"; dyn = 0
        # An expansion followed by a docker subcommand may itself be docker.
        for (k = 1; k < d && k < NT; k++)
            if (index(TK[k], "$") && LT[k + 1] ~ /^(run|create|exec|rm|rmi|remove|kill|prune|stop|restart|pause|down|compose|container|image|system|volume|network|builder|buildx|context|plugin|swarm|node|service|stack|secret|config|manifest|trust|checkpoint|-.*)$/) dyn = 1
        if (cw < d) {
            w = LT[cw]
            # A command name that is an expansion (no literal /) could be
            # eval, cd, source, or a function.
            if (index(w, "$") && !index(w, "/")) TAINT = 1
            if (w ~ /^(eval|source|\.|read|mapfile|readarray|getopts|let|declare|typeset|local|readonly|set|shopt|trap|alias|builtin|command|exec|env|pushd|popd|dirs|coproc|function|for|while|until|select|if|case|\{|\[\[|wait|enable|fc)$/ || w ~ /\/env$/) TAINT = 1
            if (w == "printf" && cw < NT && TK[cw + 1] ~ /^-/) TAINT = 1
            if (w == "export" || w == "unset") {
                for (k = cw + 1; k < d; k++) {
                    if (TK[k] ~ /^-/ && w == "export") TAINT = 1
                    if (TK[k] ~ /^IFS(\+?=|$)/) TAINT = 1
                }
            }
            if (kind == "C" && cw == 1) {
                if (w == "cd") mut = "C"
                else if (w == "export") mut = "E"
                else if (w == "unset") mut = "X"
            }
        } else if (kind == "C" && j == NT + 1) mut = "A"
        for (k = 1; k < d; k++) {
            if (TK[k] ~ /^IFS\+?=/) TAINT = 1
            if (TK[k] ~ /^[A-Za-z_][A-Za-z0-9_]*\[/ && TK[k] ~ /[]][+]?=/) TAINT = 1
            if (mut == "A" || ((mut == "E" || mut == "X") && k > cw)) continue
            if (isassign(TK[k])) {
                name = TK[k]; sub(/\+?=.*/, "", name); OUT = OUT "U\t" name "\n"
            } else if (k > cw && LT[cw] == "unset" && TK[k] ~ /^[A-Za-z_][A-Za-z0-9_]*$/) {
                OUT = OUT "U\t" TK[k] "\n"
            } else if ((LT[k] == "cd" || LT[k] ~ /\/cd$/) && !(mut == "C" && k == 1)) {
                OUT = OUT "W\n"
            }
        }
        if (d <= NT || mut != "-" || dyn)
            OUT = OUT "S\t" kind "\t" LIST "\t" POS "\t" CHAIN "\t" SQ "\t" mut "\t" FOREIGN "\n" SEG "\n" lseg "\n"
    }
    function endseg(term,   kind) {
        flushtok(); DROP = 0
        if (NT > 0) {
            kind = (NESTED || DEPTH > 0 || PIPEIN || term == "|" || term == "&") ? "N" : "C"
            emit(kind); PEND = 0
        } else if (term == ";" && PEND) {
            return    # newline right after && || |: the list goes on
        }
        SEG = ""; NT = 0
        if (term == "|") { PIPEIN = 1; PEND = 1; return }
        PIPEIN = 0
        if (term == ";" || term == "&") { LIST = ++LISTID; POS = 0; CHAIN = 1; PEND = 0 }
        else if (term == "&&") { POS++; PEND = 1 }
        else if (term == "||") { POS++; CHAIN = 0; PEND = 1 }
    }
    # Tokenize nested code (only if it mentions docker: nested code runs in
    # a subshell or child shell, so it cannot change this shell).
    # Is the current segment handing its quoted code to something that runs
    # it on another host, as another user or in a container?
    function foreign(   m, k, w, su) {
        m = split(SEG, FA, "\t"); if (HAVE) FA[++m] = TOK
        su = 0
        for (k = 1; k <= m; k++) {
            w = tolower(FA[k]); sub(/^.*\//, "", w)
            if (w ~ /^(ssh|su|runuser|machinectl|pkexec|kubectl|docker|docker\.exe|podman|nerdctl|chroot|nsenter|unshare)$/) return 1
            if (w == "sudo" || w == "doas") su = 1
            else if (su && (w ~ /^-[a-z]*[id]/ || w ~ /^--(login|chdir)/)) return 1
        }
        return 0
    }
    function nest(text, sq, ph, fo,   t, sSEG, sNT, sTOK, sHAVE, sLIST, sPOS, sCHAIN, sPIPE, sPEND, sDEPTH, sNEST, sSQ, sFO) {
        t = text; gsub(/[\\"\047]/, "", t)
        if (tolower(t) !~ /docker/) return
        sSEG = SEG; sNT = NT; sTOK = TOK; sHAVE = HAVE; sLIST = LIST; sPOS = POS
        sCHAIN = CHAIN; sPIPE = PIPEIN; sPEND = PEND; sDEPTH = DEPTH; sNEST = NESTED; sSQ = SQ; sFO = FOREIGN
        FOREIGN = fo
        tokenize(text, 1, sq, ph)
        SEG = sSEG; NT = sNT; TOK = sTOK; HAVE = sHAVE; LIST = sLIST; POS = sPOS
        CHAIN = sCHAIN; PIPEIN = sPIPE; PEND = sPEND; DEPTH = sDEPTH; NESTED = sNEST; SQ = sSQ; FOREIGN = sFO
    }
    function tokenize(s, nested, sq, ph,   n, i, c, c2, j, inner, t) {
        SEG = ""; NT = 0; TOK = ""; HAVE = 0
        LIST = ++LISTID; POS = 0; CHAIN = 1; PIPEIN = 0; PEND = 0; DEPTH = 0
        NESTED = nested; SQ = sq
        n = length(s)
        for (i = 1; i <= n; i++) {
            c = substr(s, i, 1)
            if (c == "\\") {
                c2 = substr(s, i + 1, 1); i++
                if (c2 == "\n" || c2 == "") continue
                if (c2 == "$") addc("$[0]"); else addc(c2)
                continue
            }
            if (c == "\047") {
                for (j = i + 1; j <= n && substr(s, j, 1) != "\047"; j++) ;
                inner = substr(s, i + 1, j - i - 1)
                nest(inner, 1, 0, FOREIGN || foreign())
                t = inner; gsub(/\$/, "$[0]", t); addc(t)
                i = j; continue
            }
            if (c == "\034") {
                # Heredoc body: nested code (H1: fed to a shell) or data
                # whose substitutions this shell runs (H0).
                t = substr(s, i + 1, 2); j = skip_hd(s, i, n)
                if (t == "H0" || t == "H1" || t == "H2") {
                    inner = (substr(s, j - 2, 3) == "\034HE") ? substr(s, i + 4, j - i - 6) : substr(s, i + 4)
                    nest(inner, (t == "H0") ? sq : 1, 0, FOREIGN || t == "H2")
                }
                i = j; continue
            }
            if (c == "$" && substr(s, i + 1, 1) == "\"") continue    # $"..." is "..."
            if (c == "$" && substr(s, i + 1, 1) == "\047") {
                # $'...': escapes make the value opaque.
                for (j = i + 2; j <= n && substr(s, j, 1) != "\047"; j++) if (substr(s, j, 1) == "\\") j++
                inner = substr(s, i + 2, j - i - 2)
                nest(inner, 1, 0, FOREIGN || foreign())
                t = inner; gsub(/\$/, "$[0]", t)
                addc(index(t, "\\") ? "$[0]" t : t)
                i = j; continue
            }
            if (c == "\"") { i = dquote(s, i + 1, n, sq, ph); continue }
            if (c == "`") { i = bquote(s, i, n, sq); addc(RT); continue }
            if (c == "$") { i = dollar(s, i, n, sq, ph); addc(RT); continue }
            if ((c == "<" || c == ">") && substr(s, i + 1, 1) == "(") {
                j = match_paren(s, i + 2, n)
                inner = substr(s, i + 2, j - i - 2)
                t = newsub(c "(" inner ")")
                nest(inner, sq, 0, FOREIGN)
                addc(t); i = j; continue
            }
            if (c == "<" || c == ">" || (c == "&" && substr(s, i + 1, 1) == ">")) {
                # Redirection: not an argument. Drop a leading fd number,
                # the operator, and its target word.
                if (HAVE && TOK ~ /^[0-9]+$/) { TOK = ""; HAVE = 0 } else flushtok()
                while (i < n && substr(s, i + 1, 1) ~ /[<>&|]/) i++
                c2 = substr(s, i + 1, 1)
                if (c2 == "-" && substr(s, i, 1) == "&") { i++; continue }   # >&- has no target
                if (c2 == "-" && substr(s, i, 1) == "<") i++                 # <<-
                DROP = 1; continue
            }
            if (c == "#" && !HAVE) {
                while (i < n && substr(s, i + 1, 1) != "\n") i++
                continue
            }
            if (c == " " || c == "\t") { flushtok(); continue }
            if (c == "\n" || c == ";") { endseg(";"); continue }
            if (c == "&") {
                c2 = substr(s, i + 1, 1)
                if (c2 == "&") { endseg("&&"); i++; continue }
                endseg("&"); continue
            }
            if (c == "|") {
                c2 = substr(s, i + 1, 1)
                if (c2 == "|") { endseg("||"); i++; continue }
                if (c2 == "&") i++
                endseg("|"); continue
            }
            if (c == "(") {
                if (substr(s, i + 1, 1) == "(") TAINT = 1
                if (HAVE && TOK ~ /^[A-Za-z_][A-Za-z0-9_]*\+?=$/) TAINT = 1
                for (j = i + 1; j <= n && substr(s, j, 1) ~ /[ \t]/; j++) ;
                if (substr(s, j, 1) == ")") TAINT = 1
                endseg("("); DEPTH++; continue
            }
            if (c == ")") { endseg(")"); if (DEPTH > 0) DEPTH--; continue }
            addc(c)
        }
        endseg(";")
    }
    { buf = buf $0 "\n" }
    END {
        TAINT = 0; CASESUB = 0; NSUB = 0; LISTID = 0; OUT = ""; MAPS = ""; DROP = 0; FOREIGN = 0
        tokenize(buf, 0, 0, 0)
        printf "G\t%d\t%d\n%s%s", TAINT, CASESUB, MAPS, OUT
    }'
}

# Lexically normalize a path (collapse //, resolve . and ..) so `//`, `/.`,
# `/x/..` all compare equal to `/`. Falls back to the raw value without realpath.
norm_path() {
    case "$1" in /*) realpath -m -s -- "$1" 2>/dev/null || printf '%s\n' "$1" ;; *) printf '%s\n' "$1" ;; esac
}

# Resolve symlinks too (e.g. a link pointing at /). Empty if unavailable.
resolved_path() {
    case "$1" in /*) realpath -m -- "$1" 2>/dev/null ;; esac
}

# A host path whose bind mount grants host-level access: the root itself or a
# root alias (/proc/<pid>/root), or system dirs: /etc /root /proc /sys /dev
# /boot /run /var/run, or the /home parent itself. Ordinary project dirs under
# /home/<user>/... are fine.
is_sensitive_path() {
    case "$1" in
        /|/home) return 0 ;;
        /etc|/etc/*|/root|/root/*|/proc|/proc/*|/sys|/sys/*|/dev|/dev/*|/boot|/boot/*) return 0 ;;
        /run|/run/*|/var/run|/var/run/*) return 0 ;;
    esac
    return 1
}

# Absolute host path: check both the lexical form (//, /x/.., /.) and the
# symlink-resolved form.
is_sensitive_abs() {
    local lex res
    lex=$(norm_path "$1"); is_sensitive_path "$lex" && return 0
    res=$(resolved_path "$1"); [ -n "$res" ] && is_sensitive_path "$res" && return 0
    case "$(lc "${res:-$lex}")" in *docker.sock) return 0 ;; esac
    return 1
}

# --- Literal value tracking -------------------------------------------------
# Two views of the shell state. View 0: what holds after every statement seen
# so far, whichever way && / || went. View 1: what holds for a command whose
# list so far is all &&, so everything before it in the list ran and
# succeeded. Variables: parallel arrays of names, values and known flags
# (bash 3.2: no associative arrays). A variable that was never assigned, or
# was changed in a way we can't follow, is unknown. The cwd is a set of
# candidates (a `cd /x;` that may fail adds /x and keeps the old one).
VN=(); V0=(); K0=(); V1=(); K1=()
C0=("$HOOK_CWD"); CU0=0; C1=("$HOOK_CWD"); CU1=0
HOME_UNK=0
CUR_LIST=""
SUBTXT=()
# Per docker invocation: CUR_FOREIGN=1 for code run on another host, as
# another user or in a container; REL_UNK=1 when docker itself runs in
# another directory (sudo -i, sudo -D, find -execdir, compose project dir),
# so relative sources can't be resolved even though $PWD can.
CUR_FOREIGN=0
REL_UNK=0

var_idx() {
    local i=0 n=${#VN[@]}
    while [ "$i" -lt "$n" ]; do
        if [ "${VN[i]}" = "$1" ]; then VI=$i; return 0; fi
        i=$((i + 1))
    done
    VI=$n; VN[n]="$1"; V0[n]=""; K0[n]=0; V1[n]=""; K1[n]=0
}

forget_var() {
    case "$1" in
        HOME) HOME_UNK=1 ;;
        PWD|OLDPWD|CDPATH) CU0=1; CU1=1 ;;
        *) var_idx "$1"; K0[VI]=0; K1[VI]=0 ;;
    esac
}

# View 1 starts each and-or list as a copy of view 0.
start_list() {
    local i=0 n=${#VN[@]}
    while [ "$i" -lt "$n" ]; do V1[i]="${V0[i]}"; K1[i]="${K0[i]}"; i=$((i + 1)); done
    C1=("${C0[@]}"); CU1=$CU0
}

# lookup NAME VIEW PWD SQ -> REPLY. PWD is "" when the cwd isn't known.
# In code from single quotes (SQ=1) only $HOME and $PWD are known. LK is the
# variable's known state (1 known, 2 see do_assign, 0 otherwise).
lookup() {
    LK=0
    case "$1" in
        HOME) [ "$HOME_UNK" = 0 ] && [ "$CUR_FOREIGN" = 0 ] && [ -n "${HOME:-}" ] || return 1; REPLY="$HOME"; return 0 ;;
        PWD) [ -n "$3" ] || return 1; REPLY="$3"; return 0 ;;
    esac
    [ "$4" = 0 ] || return 1
    local i=0 n=${#VN[@]}
    while [ "$i" -lt "$n" ]; do
        if [ "${VN[i]}" = "$1" ]; then
            if [ "$2" = 1 ]; then
                LK="${K1[i]}"; REPLY="${V1[i]}"
            else
                LK="${K0[i]}"; REPLY="${V0[i]}"
            fi
            [ "$LK" = 1 ]; return
        fi
        i=$((i + 1))
    done
    return 1
}

# subst_vars WORD VIEW PWD SQ -> REPLY. Expands a leading ~ and $NAME /
# ${NAME} of known variables. Fails (returns 1) on anything else: unknown
# names, ${...} operators, placeholders $[n], ~user, glob or brace
# characters in the literal text.
subst_vars() {
    local w="$1" out="" lit="" pre name
    case "$w" in *'$'*|'~'*) [ "$CTX_UNTRUSTED" = 0 ] || return 1 ;; esac
    case "$w" in
        '~'|'~/'*) lookup HOME "$2" "$3" "$4" || return 1; out="$REPLY"; w="${w#\~}" ;;
        '~'*) return 1 ;;
    esac
    while :; do
        case "$w" in *'$'*) ;; *) break ;; esac
        pre="${w%%\$*}"; w="${w#*\$}"
        out="$out$pre"; lit="$lit$pre"
        case "$w" in
            '{'*)
                name="${w#\{}"; name="${name%%\}*}"
                case "$name" in ''|[0-9]*|*[!A-Za-z0-9_]*) return 1 ;; esac
                # $name is [A-Za-z0-9_] only, so it is safe in a pattern.
                case "$w" in "{$name}"*) w="${w#\{$name\}}" ;; *) return 1 ;; esac
                ;;
            [A-Za-z_]*) name="${w%%[!A-Za-z0-9_]*}"; w="${w#$name}" ;;
            *) return 1 ;;
        esac
        lookup "$name" "$2" "$3" "$4" || return 1
        out="$out$REPLY"
    done
    out="$out$w"; lit="$lit$w"
    case "$lit" in *'*'*|*'?'*|*'['*|*'{'*) return 1 ;; esac
    REPLY="$out"
}

# The single cwd of view 1, or "" if it isn't known for certain.
pwd1() {
    REPLY=""
    [ "$CU1" = 0 ] && [ "${#C1[@]}" -eq 1 ] && REPLY="${C1[0]}"
    return 0
}

# NAME=VALUE in a certain top-level statement. $2: both (first in its
# list: always runs), chain (runs whenever a later && command runs), none.
do_assign() {
    local name="${1%%=*}" val="${1#*=}" v="" known=0 p
    case "$name" in *+) forget_var "${name%+}"; return 0 ;; esac
    case "$name" in HOME|PWD|OLDPWD|CDPATH) forget_var "$name"; return 0 ;; esac
    # Variables the shell changes by itself.
    case "$name" in
        _|RANDOM|SRANDOM|SECONDS|LINENO|BASHPID|EPOCHSECONDS|EPOCHREALTIME|HISTCMD|DIRSTACK|FUNCNAME|GROUPS|PIPESTATUS|OPTIND|OPTARG|REPLY|PPID|UID|EUID|SHLVL|BASH_*|COMP_*)
            forget_var "$name"; return 0 ;;
    esac
    if [ "$2" != none ]; then
        pwd1; p="$REPLY"
        if subst_vars "$val" 1 "$p" 0; then
            v="$REPLY"
            # Unquoted $NAME later would glob, split or tilde-expand these.
            case "$v" in *[[:space:]]*|*'*'*|*'?'*|*'['*|*'~'*|*'$'*) ;; *) known=1 ;; esac
        fi
        # 2: not trackable, but the literal starts with an option (F="-v /:/h").
        p="${val#"${val%%[![:space:]]*}"}"
        case "$known$p" in 0-*) known=2 ;; esac
    fi
    var_idx "$name"
    case "$2" in
        both) V0[VI]="$v"; K0[VI]=$known; V1[VI]="$v"; K1[VI]=$known ;;
        chain) V1[VI]="$v"; K1[VI]=$known; K0[VI]=0 ;;
        *) K0[VI]=0; K1[VI]=0 ;;
    esac
}

# cd in a certain top-level statement: only `cd /absolute/literal` is
# followed. It may fail and leave the shell where it was, so view 0 keeps
# the old candidates; a later && command knows it succeeded (view 1).
do_cd() {
    local t p
    # (Redirections such as 2>/dev/null were already dropped by the tokenizer.)
    if [ "${#toks[@]}" -eq 2 ]; then
        pwd1; p="$REPLY"
        if subst_vars "${toks[1]}" 1 "$p" 0; then
            t="$REPLY"
            case "$t" in
                /*)
                    case "$1" in both|chain) C1=("$t"); CU1=0 ;; esac
                    [ "$CU0" = 1 ] || C0[${#C0[@]}]="$t"
                    return 0
                    ;;
            esac
        fi
    fi
    CU0=1; CU1=1
}

# Placeholders back to the text the user wrote (for messages).
unmap() {
    local s="$1" out="" pre num
    while :; do
        case "$s" in *'$['*) ;; *) break ;; esac
        pre="${s%%\$\[*}"; s="${s#*\$\[}"
        num="${s%%]*}"
        case "$num" in
            ''|*[!0-9]*) out="$out$pre\$["; continue ;;
        esac
        s="${s#*]}"
        if [ "$num" = 0 ]; then out="$out$pre\$"; else out="$out$pre${SUBTXT[num]:-}"; fi
    done
    REPLY="$out$s"
}

UNRESOLVED=0
UNRESOLVED_KIND=""
UNRESOLVED_WHAT=""
set_unresolved() {
    [ "$UNRESOLVED" = 1 ] && return 0
    UNRESOLVED=1; UNRESOLVED_KIND="$1"
    unmap "$2"; UNRESOLVED_WHAT="$REPLY"
}

# One mount source, already expanded: $1 source, $2 cwd ("" if unknown).
# 0 sensitive, 1 fine (or a named volume), 2 can't tell.
src_one() {
    local path
    case "$1" in
        "") return 2 ;;
        /*) path="$1" ;;
        .*|*/*) [ -n "$2" ] && [ "$REL_UNK" = 0 ] || return 2; path="$2/$1" ;;
        *) return 1 ;;
    esac
    is_sensitive_abs "$path"
}

# check_src RAW KIND: expand RAW against every cwd candidate, then check the
# source: KIND v = text before the first ':' (-v), m = src=/source= fields
# (--mount). 0 dangerous, 1 fine, 2 can't tell.
check_src() {
    local raw="$1" kind="$2" c exp rest field rc=1 r
    local -a cands
    if [ "$CUR_CU" = 1 ]; then cands=(""); else cands=("${CUR_CANDS[@]}"); fi
    for c in "${cands[@]}"; do
        subst_vars "$raw" "$CUR_VIEW" "$c" "$CUR_SQ" || return 2
        exp="$REPLY"
        if [ "$exp" != "$raw" ]; then
            case "$(lc "$exp")" in *docker.sock*) return 0 ;; esac
        fi
        if [ "$kind" = v ]; then
            src_one "${exp%%:*}" "$c"; r=$?
            [ "$r" = 0 ] && return 0
            [ "$r" = 2 ] && rc=2
        else
            rest="$exp"
            while :; do
                field="${rest%%,*}"
                case "$field" in
                    [Ss][Rr][Cc]=*|[Ss][Oo][Uu][Rr][Cc][Ee]=*)
                        src_one "${field#*=}" "$c"; r=$?
                        [ "$r" = 0 ] && return 0
                        [ "$r" = 2 ] && rc=2
                        ;;
                esac
                [ "$field" = "$rest" ] && break
                rest="${rest#*,}"
            done
        fi
    done
    return $rc
}

# -v / --volume value. Returns 0 when it grants host-level access or mounts
# the docker socket. Only the text before the first ':' names the host
# path, so an expansion after it (/x:$TARGET) doesn't matter.
is_dangerous_volume() {
    local raw="$1" part r
    case "$(lc "$raw")" in *docker.sock*) return 0 ;; esac
    part="${raw%%:*}"
    case "$part" in
        *'$'*) check_src "$raw" v ;;
        *) check_src "$part" v ;;
    esac
    r=$?
    if [ "$r" = 2 ]; then
        if [ -n "$part" ]; then set_unresolved mount "$part"; else set_unresolved mount "$raw"; fi
    fi
    [ "$r" = 0 ]
}

# --mount value: type=bind,src=/,dst=/h  or anything mounting docker.sock
is_dangerous_mount() {
    local r
    case "$(lc "$1")" in *docker.sock*) return 0 ;; esac
    check_src "$1" m; r=$?
    if [ "$r" = 2 ]; then
        # Name the src= field when it is the part that can't be resolved.
        local f rest="$1" what="$1"
        while :; do
            f="${rest%%,*}"
            case "$f" in
                [Ss][Rr][Cc]=*'$'*|[Ss][Oo][Uu][Rr][Cc][Ee]=*'$'*) what="${f#*=}"; break ;;
            esac
            [ "$f" = "$rest" ] && break
            rest="${rest#*,}"
        done
        set_unresolved mount "$what"
    fi
    [ "$r" = 0 ]
}

# Value of a security-relevant option (--network, --cap-add, ...). $1 is
# the option name (lowercase), $2 the raw value. A value that can't be
# resolved asks.
opt_value_dangerous() {
    local v="$2"
    case "$v" in
        *'$'*) subst_vars "$v" "$CUR_VIEW" "" "$CUR_SQ" || { set_unresolved opt "$2"; return 1; }; v="$REPLY" ;;
    esac
    case "$1" in
        --device) case "$v" in /dev/*) return 0 ;; esac; return 1 ;;
    esac
    v=$(lc "$v")
    case "$1" in
        --cap-add) case "$v" in all|sys_admin|cap_sys_admin) return 0 ;; esac ;;
        --security-opt) case "$v" in *unconfined*) return 0 ;; esac ;;
        *) [ "$v" = host ] && return 0 ;;
    esac
    return 1
}

# Unquoted brace expansion turns one word into several (--{privileged,rm}).
# Quotes are gone by now, so any {a,b} or {1..3} counts.
has_braces() { case "$1" in *'{'*','*'}'*|*'{'*'..'*'}'*) return 0 ;; esac; return 1; }

# Does a substitution in word $1 name a dangerous option in its own text
# ($(echo --privileged), ${X:---privileged}, $(echo -v /:/h))? -v counts
# only before a word with `:` or at the end, so `grep -v x` doesn't.
# A subshell, so `set -f` stays local.
has_evidence() (
    s="$1"; IFS=$' \t\n'; set -f
    while :; do
        case "$s" in *'$['*) ;; *) exit 1 ;; esac
        s="${s#*\$\[}"; num="${s%%]*}"; s="${s#*]}"
        case "$num" in ''|0|*[!0-9]*) continue ;; esac
        prev=""
        for w in $(lc "${SUBTXT[num]:-}"); do
            o=""; case "$w" in *--*) o="--${w##*--}"; o="${o%%[=\}\)\"\']*}" ;; esac
            case "$o" in
                --privileged|--use-api-socket|--cap-add|--security-opt|--device|--net|--network|--pid|--ipc|--uts|--userns|--volume|--mount) exit 0 ;;
            esac
            case "$prev:$w" in -v:*:*|*:-v?*:*) exit 0 ;; esac
            prev="$w"
        done
        case "$prev" in -v|-v[\)\`\}\"\']*) exit 0 ;; esac
    done
)

# The first positional (image, container or service). Returns 0 for an
# unresolvable expansion with no sign of danger (it may be empty or a flag,
# so the caller reads on). Asks on braces, a known value that is an option or
# splits, a variable last assigned a literal option (F="-v /:/h", even where
# values aren't trusted) and substitution text naming a dangerous flag.
pos_word() {
    local name
    has_braces "$1" && { set_unresolved opt "$1"; return 1; }
    case "$1" in *'$'*) ;; *) return 1 ;; esac
    if subst_vars "$1" "$CUR_VIEW" "" "$CUR_SQ"; then
        case "$REPLY" in -*|*[[:space:]]*) set_unresolved opt "$1" ;; esac
        return 1
    fi
    name="${1#\$}"; name="${name#\{}"; name="${name%\}}"; LK=0
    case "$name" in
        ''|[0-9]*|*[!A-Za-z0-9_]*) ;;
        *) lookup "$name" "$CUR_VIEW" "" "$CUR_SQ" && case "$REPLY" in -*) LK=2 ;; esac ;;
    esac
    if [ "$LK" = 2 ] || has_evidence "$1"; then set_unresolved opt "$1"; return 1; fi
    return 0
}

# Long run/create/exec (and compose run) flags that take no value. Any other
# long flag without `=` is assumed to consume the next token, so an unknown
# flag can only make the scan go further (toward a prompt), never stop early.
is_bool_long() {
    case "$1" in
        --rm|--init|--privileged|--use-api-socket|--read-only|--interactive|--tty|--detach|--publish-all|--sig-proxy|--no-healthcheck|--oom-kill-disable|--disable-content-trust|--quiet|--help|--no-deps|--service-ports|--use-aliases|--build|--remove-orphans|--quiet-pull|--quiet-build|--no-tty) return 0 ;;
    esac
    return 1
}

# Short-flag cluster (original case: -P is boolean, -p takes a value).
# Returns 0 when the cluster's value is the NEXT token (-v, -itv, -e), 1 when
# it is all booleans (-it, -dP) or the value is attached (-p8080:80, -v/:/h),
# 2 when an expansion sits where a flag letter should be (-$X, -it$X).
short_takes_next() {
    local s="${1#-}" c
    while [ -n "$s" ]; do
        c="${s:0:1}"; s="${s:1}"
        case "$c" in
            d|i|t|P|q|T) ;;
            '$') return 2 ;;
            *) [ -z "$s" ] && return 0; return 1 ;;
        esac
    done
    return 1
}

# Privileged / host-namespace flags among the options of a run/create/exec,
# starting at index $1 of the global toks/ltoks arrays. Stops at the first
# positional (image, container or service): everything after it is the
# container's own command line. Returns 0 if any dangerous flag is present.
# Options it can't read (an expansion as a flag, or as a mount source) set
# UNRESOLVED and the scan goes on, as it does past an unresolved positional.
has_privileged_flags() {
    local i="$1" n=${#toks[@]} tok ltok next rest r
    while ((i < n)); do
        tok="${toks[i]}"; ltok="${ltoks[i]}"; next="${toks[i+1]:-}"
        case "$tok" in
            --) pos_word "$next"; return 1 ;;
            -?*) ;;
            *) pos_word "$tok" || return 1; ((i++)); continue ;;
        esac
        case "$tok" in
            --*) case "${tok%%=*}" in *'$'*) set_unresolved opt "$tok" ;; esac ;;
        esac
        has_braces "$tok" && set_unresolved opt "$tok"
        case "$ltok" in
            --privileged=false|--privileged=0|--use-api-socket=false|--use-api-socket=0) ;;
            --privileged*) return 0 ;;
            # Mounts the docker API socket into the container.
            --use-api-socket*) return 0 ;;
            --cap-add=*|--security-opt=*|--net=*|--network=*|--pid=*|--ipc=*|--uts=*|--userns=*|--device=*)
                opt_value_dangerous "${ltok%%=*}" "${tok#*=}" && return 0 ;;
            --cap-add|--security-opt|--net|--network|--pid|--ipc|--uts|--userns|--device)
                opt_value_dangerous "$ltok" "$next" && return 0 ;;
            -v=*|--volume=*) is_dangerous_volume "${tok#*=}" && return 0 ;;
            -v|--volume) is_dangerous_volume "$next" && return 0 ;;
            # Short-flag bundle containing v (-v/:/h, -itv /:/h, -itv/:/h):
            # getopt-style, everything after the first v is the value; if
            # nothing follows, the value is the next token. Long options (--*)
            # never match because the second char must be a letter.
            -v?*|-[a-z]*v*)
                rest="${tok#-}"; rest="${rest#*[vV]}"; rest="${rest#=}"
                is_dangerous_volume "${rest:-$next}" && return 0
                ;;
            --mount=*) is_dangerous_mount "${tok#*=}" && return 0 ;;
            --mount) is_dangerous_mount "$next" && return 0 ;;
        esac
        # Step over this flag's value, if it takes the next token. A value
        # with brace expansion becomes several words: -e {A=1,--privileged}.
        case "$ltok" in
            --*=*) ;;
            --*) is_bool_long "$ltok" || { has_braces "$next" && set_unresolved opt "$next"; ((i++)); } ;;
            *)
                short_takes_next "$tok"; r=$?
                if [ "$r" = 0 ]; then
                    has_braces "$next" && set_unresolved opt "$next"
                    ((i++))
                elif [ "$r" = 2 ]; then
                    set_unresolved opt "$tok"
                fi
                ;;
        esac
        ((i++))
    done
    return 1
}

DESTRUCTIVE=0
PRIVILEGED=0
DISRUPTIVE=0
# Set when something anywhere on the command line could change variables
# or the cwd in a way that isn't followed in order (loops, functions, eval,
# source, read, IFS, arithmetic, ...). Then only literal absolute mount
# sources are trusted.
CTX_UNTRUSTED=0
CASESUB=0
SAW_DOCKER=0

# Classify one docker invocation in the current segment. $1=1 when the binary
# was docker-compose; $2 is the index of the first token after the binary in
# the global toks (original case) / ltoks (lowercased) arrays. Names
# (options, groups, subcommands) are compared in ltoks; values such as mount
# paths come from toks so symlinks and real paths resolve.
classify() {
    local compose="$1" i="$2"
    local -a l=("${ltoks[@]}")
    local n=${#toks[@]} group="" sub=""

    if [ "$compose" = "0" ]; then
        # Skip docker global options
        while ((i < n)); do
            case "${l[i]}" in
                *'$'*|*'{'*','*'}'*|*'{'*'..'*'}'*) break ;;
                -*=*) ((i++)) ;;
                -*) if is_global_value_opt "${l[i]}"; then ((i += 2)); else ((i++)); fi ;;
                *) break ;;
            esac
        done
        ((i < n)) || return 0
        if [ "${l[i]}" = "compose" ]; then
            compose=1; ((i++))
        elif is_mgmt_group "${l[i]}"; then
            group="${l[i]}"; ((i++))
        fi
    fi

    # Find the subcommand, skipping options of the group / compose
    while ((i < n)); do
        case "${l[i]}" in
            *'$'*|*'{'*','*'}'*|*'{'*'..'*'}'*) sub='$'; break ;;
            -*=*) ((i++)) ;;
            -*) if [ "$compose" = "1" ] && is_compose_value_opt "${l[i]}"; then ((i += 2)); else ((i++)); fi ;;
            *) sub="${l[i]}"; break ;;
        esac
    done
    [ -n "$sub" ] || return 0

    case "$sub" in
        # An unknown subcommand may be run: read the options after it.
        '$') if has_braces "${toks[i]}" || has_evidence "${toks[i]}"; then set_unresolved opt "${toks[i]}"
             elif has_privileged_flags $((i + 1)); then PRIVILEGED=1; fi ;;
        rm|rmi|remove|kill|prune|down) DESTRUCTIVE=1 ;;
        stop|restart|pause) DISRUPTIVE=1 ;;
        run|create|exec)
            # `docker run`, `docker container run`, `docker compose run` ...
            # Compose may resolve relative paths against its project
            # directory (-f, --project-directory, or a parent folder).
            if [ -z "$group" ] || [ "$group" = "container" ]; then
                local rel="$REL_UNK"
                [ "$compose" = 1 ] && REL_UNK=1
                has_privileged_flags $((i + 1)) && PRIVILEGED=1
                REL_UNK="$rel"
            fi
            ;;
    esac
    return 0
}

# toks[$1] is an expansion followed by something like a docker subcommand
# ($X run ..., sudo $D rm ...). If it resolves to docker, classify it; if it
# can't be resolved and the rest would prompt as a docker command, ask.
dyn_classify() {
    local w="${toks[$1]}" b d=$DESTRUCTIVE p=$PRIVILEGED s=$DISRUPTIVE
    case "$w" in */*) return 0 ;; esac
    if subst_vars "$w" "$CUR_VIEW" "" "$CUR_SQ"; then
        b=$(lc "${REPLY##*/}")
        case "$b" in
            docker|docker.exe) classify 0 $(($1 + 1)) ;;
            docker-compose|docker-compose.exe) classify 1 $(($1 + 1)) ;;
        esac
        return 0
    fi
    DESTRUCTIVE=0; PRIVILEGED=0; DISRUPTIVE=0
    classify 0 $(($1 + 1))
    [ "$DESTRUCTIVE$PRIVILEGED$DISRUPTIVE" = 000 ] || set_unresolved cmd "$w"
    DESTRUCTIVE=$d; PRIVILEGED=$p; DISRUPTIVE=$s
}

# Apply one top-level statement to the tracked state, then classify the
# docker invocations in it.
handle_segment() {
    local kind="$1" list="$2" pos="$3" chain="$4" sq="$5" mut="$6" mode view k

    if [ "$kind" = C ]; then
        if [ "$list" != "$CUR_LIST" ]; then start_list; CUR_LIST="$list"; fi
        if [ "$pos" = 0 ]; then mode=both
        elif [ "$chain" = 1 ]; then mode=chain
        else mode=none; fi
        case "$mut" in
            A) for ((k = 0; k < ${#toks[@]}; k++)); do do_assign "${toks[k]}" "$mode"; done ;;
            E) for ((k = 1; k < ${#toks[@]}; k++)); do
                    case "${toks[k]}" in [A-Za-z_]*=*) do_assign "${toks[k]}" "$mode" ;; esac
                done ;;
            X) for ((k = 1; k < ${#toks[@]}; k++)); do
                    case "${toks[k]}" in -*) ;; *) forget_var "${toks[k]}" ;; esac
                done ;;
            C) do_cd "$mode" ;;
        esac
        view=0; [ "$chain" = 1 ] && view=1
    else
        view=0
    fi

    CUR_VIEW=$view; CUR_SQ=$sq; CUR_FOREIGN=$7; REL_UNK=0
    if [ "$view" = 1 ]; then CUR_CANDS=("${C1[@]}"); CUR_CU=$CU1
    else CUR_CANDS=("${C0[@]}"); CUR_CU=$CU0; fi
    [ "$CTX_UNTRUSTED" = 1 ] && CUR_CU=1
    [ "$CUR_FOREIGN" = 1 ] && CUR_CU=1

    local seen=0 su=0
    for ((k = 0; k < ${#toks[@]}; k++)); do
        case "${ltoks[k]}" in
            docker|*/docker|docker.exe|*/docker.exe) SAW_DOCKER=1; seen=1; classify 0 $((k + 1)) ;;
            docker-compose|*/docker-compose|docker-compose.exe|*/docker-compose.exe) SAW_DOCKER=1; seen=1; classify 1 $((k + 1)) ;;
            *'$'*) [ "$seen" = 1 ] || dyn_classify "$k" ;;
            sudo|*/sudo|doas|*/doas) su=1 ;;
            # The docker after these runs in another directory.
            -execdir|-okdir) REL_UNK=1 ;;
            --login|--chdir*) [ "$su" = 1 ] && [ "$seen" = 0 ] && REL_UNK=1 ;;
            -[a-z]*)
                if [ "$su" = 1 ] && [ "$seen" = 0 ]; then
                    case "${toks[k]}" in -i*|-[A-Za-z]*i*|-D*) REL_UNK=1 ;; esac
                fi
                ;;
        esac
    done
}

# Heredoc bodies that are data and non-shell interpreter code are dropped
# first. Case is preserved; names are lowercased where they are compared.
SHELL_TEXT=$(printf '%s\n' "$COMMAND" | strip_heredocs | strip_interp_code)

# Second fast path: docker was only mentioned in data (heredoc, python -c).
printf '%s' "$SHELL_TEXT" | tr -d "\\\\\"'" | grep -qi 'docker' || exit 0

TAB=$(printf '\t')
if ! TOKOUT=$(printf '%s\n' "$SHELL_TEXT" | tokenize_shell); then
    emit_ask "Couldn't parse this command to check its docker options. Allow?"
    exit 0
fi

while IFS= read -r line <&3; do
    case "$line" in
        "S$TAB"*)
            IFS="$TAB" read -r _ s_kind s_list s_pos s_chain s_sq s_mut s_fo <<< "$line"
            IFS= read -r tline <&3; IFS= read -r lline <&3
            IFS="$TAB" read -ra toks <<< "$tline"
            IFS="$TAB" read -ra ltoks <<< "$lline"
            [ "${#toks[@]}" -gt 0 ] || continue
            handle_segment "$s_kind" "$s_list" "$s_pos" "$s_chain" "$s_sq" "$s_mut" "$s_fo"
            ;;
        "U$TAB"*) forget_var "${line#U$TAB}" ;;
        W) CU0=1; CU1=1 ;;
        "P$TAB"*)
            rest="${line#P$TAB}"
            SUBTXT[${rest%%$TAB*}]="${rest#*$TAB}"
            ;;
        "G$TAB"*) IFS="$TAB" read -r _ CTX_UNTRUSTED CASESUB <<< "$line" ;;
    esac
done 3<<< "$TOKOUT"

# A `case` inside $(...) can end the substitution early for this parser,
# which could hide options; ask instead of guessing.
if [ "$CASESUB" = 1 ] && [ "$SAW_DOCKER" = 1 ]; then
    set_unresolved parse ""
fi

if [ "$DESTRUCTIVE" = "1" ]; then
    emit_ask "Destructive Docker command detected (prune/rm/rmi/kill/compose down). These commands can cause data loss. Allow?"
elif [ "$PRIVILEGED" = "1" ]; then
    emit_ask "Privileged container or dangerous flag detected (--privileged, --cap-add=ALL, --pid=host, --net=host, root volume mount, etc.). This grants elevated access to the host system."
elif [ "$UNRESOLVED" = "1" ]; then
    case "$UNRESOLVED_KIND" in
        mount) emit_ask "Can't tell which host path \`$UNRESOLVED_WHAT\` mounts. Use a literal absolute path to avoid this prompt." ;;
        cmd) emit_ask "Can't tell whether \`$UNRESOLVED_WHAT\` runs docker; as a docker command this would need a prompt. Write the command name literally to avoid this prompt." ;;
        opt) emit_ask "Can't tell what \`$UNRESOLVED_WHAT\` expands to in this docker command; it could be a dangerous flag. Write it literally to avoid this prompt." ;;
        *) emit_ask "Can't parse a \`case\` inside \$(...) in this docker command, so its options can't be checked. Allow?" ;;
    esac
elif [ "$DISRUPTIVE" = "1" ]; then
    emit_ask "Docker stop/restart/pause command detected. This will disrupt running containers and may cause service interruption."
fi

# Allow all other commands
exit 0
