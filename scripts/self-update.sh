#!/usr/bin/env bash
#
# Called from a SessionStart hook. Keeps this machine's ~/.claude in step with the repo,
# and pulls the optional ~/ruben-dev-toolkit clone when Claude Code loads something from it.
#
# Silent by design, with one exception: when it actually pulls an update it prints a
# {"systemMessage": ...} line telling the user to restart. The new config cannot apply to
# the session that fetched it, because CLAUDE.md and the output style are read at startup,
# so the user has to be told rather than left to notice.
#
# Every failure path, offline, no git, dirty tree or diverged branch, exits 0 and prints
# nothing, because a config sync must never interrupt a session.
#
# Throttled: it does nothing until INTERVAL_HOURS have passed, so it does not make a
# network call on every single session start.

set -uo pipefail

# fd 3 keeps a handle on the real stdout. Everything else is discarded, so no stray git
# output can ever be mistaken for hook JSON.
exec 3>&1
exec >/dev/null 2>&1

repo_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." 2>/dev/null && pwd)" || exit 0
toolkit_dir="$HOME/ruben-dev-toolkit"
stamp="$HOME/.claude/.claude-config-checked"
logfile="$HOME/.claude/claude-config-update.log"
# Seconds, not hours: the point is to check on every restart. This only exists to collapse
# the burst of SessionStart firings into one check. Five fire per restart, a few seconds
# apart, and the lock is released between them, so without this each would hit the network.
# Any real restart is minutes apart and checks normally.
interval_seconds="${CLAUDE_CONFIG_CHECK_SECONDS:-30}"

# A background script that exits silently on nine different conditions is unmaintainable
# without a trace. Appended, not overwritten: SessionStart fires more than once per restart
# and an overwriting log erases the run that actually did the work.
mkdir -p "$(dirname "$logfile")" 2>/dev/null
run_id="$$"
log() { printf '%s [%s] %s
' "$(date +%H:%M:%S)" "$run_id" "$*" >> "$logfile" 2>/dev/null; }

# Keep the file bounded without losing the current run.
if [ -f "$logfile" ] && [ "$(wc -l < "$logfile" 2>/dev/null || echo 0)" -gt 200 ]; then
    tail -n 80 "$logfile" > "$logfile.trim" 2>/dev/null && mv "$logfile.trim" "$logfile" 2>/dev/null
fi

log "start repo=$repo_dir git=$(command -v git || echo MISSING)"

# One writer at a time. Two concurrent runs both pass the throttle, then collide on the git
# index lock and one dies mid-pull. mkdir is atomic on every filesystem that matters.
lockdir="$HOME/.claude/.claude-config-update.lock"
if [ -d "$lockdir" ]; then
    # Read the mtime on its own. Folding a failure into the arithmetic used to yield
    # "0", which made the age the whole Unix epoch and cleared a lock another run was
    # actively holding. A mutex has to fail closed: an unreadable mtime means leave it.
    lock_mtime="$(stat -c %Y "$lockdir" 2>/dev/null || stat -f %m "$lockdir" 2>/dev/null || true)"

    case "$lock_mtime" in
        ''|*[!0-9]*)
            log "lock present but its age is unreadable, leaving it alone"
            ;;
        *)
            lock_age=$(( $(date +%s) - lock_mtime ))
            if [ "$lock_mtime" -eq 0 ]; then
                log "lock present with a zero mtime, leaving it alone"
            elif [ "$lock_age" -gt 300 ]; then
                log "clearing stale lock (${lock_age}s old)"
                rmdir "$lockdir" 2>/dev/null
            fi
            ;;
    esac
fi
if ! mkdir "$lockdir" 2>/dev/null; then
    log "another run holds the lock, skipping"
    exit 0
fi
trap 'rmdir "$lockdir" 2>/dev/null' EXIT

file_mtime() {
    # GNU stat first, BSD/macOS stat second.
    stat -c %Y "$1" 2>/dev/null || stat -f %m "$1" 2>/dev/null || echo 0
}

if [ -f "$stamp" ]; then
    age=$(( $(date +%s) - $(file_mtime "$stamp") ))
    if [ "$age" -lt "$interval_seconds" ]; then log "same restart (${age}s since last check), skipping"; exit 0; fi
fi

# Stamp before the network call, not after, so the other firings of this same restart see
# it even if the network call is slow or fails.
mkdir -p "$(dirname "$stamp")"
touch "$stamp"

# Pulls the clone in $1. Returns 0 only when it pulled something, and leaves the commit it
# came from in old_sha.
pull_repo() {
    local dir="$1" branch remote_sha local_sha
    cd "$dir" || { log "cd failed: $dir"; return 1; }
    # The clone itself, never a parent repo that happens to contain the folder.
    [ -e .git ] || { log "not a git repo: $dir"; return 1; }
    git rev-parse --git-dir >/dev/null 2>&1 || { log "not a git repo: $dir"; return 1; }

    # Never touch a tree with local work in it. The user gets to resolve that themselves.
    [ -z "$(git status --porcelain)" ] || { log "dirty tree, skipping $dir"; return 1; }

    branch="$(git rev-parse --abbrev-ref HEAD)" || { log "no branch"; return 1; }
    [ "$branch" != "HEAD" ] || { log "detached HEAD"; return 1; }
    log "$(basename "$dir") branch=$branch"

    # ls-remote asks for one ref and downloads no objects, so the common
    # "already up to date" case costs a single cheap round trip.
    remote_sha="$(git ls-remote origin "refs/heads/$branch" 2>/dev/null | cut -f1)" || { log "ls-remote failed (exit)"; return 1; }
    [ -n "$remote_sha" ] || { log "ls-remote returned nothing"; return 1; }

    local_sha="$(git rev-parse HEAD)" || { log "rev-parse failed"; return 1; }
    log "local=${local_sha:0:7} remote=${remote_sha:0:7}"
    if [ "$local_sha" = "$remote_sha" ]; then log "already current"; return 1; fi

    # Local commits that have not been pushed yet are not an update to fetch. Without this,
    # a machine that is ahead of origin pulls nothing, reinstalls, and nags on every restart.
    if git merge-base --is-ancestor "$remote_sha" "$local_sha" 2>/dev/null; then log "local is ahead of remote"; return 1; fi

    # --ff-only: if the branches have diverged, stop rather than create a merge commit
    # nobody asked for.
    git pull --ff-only origin "$branch" || { log "pull failed"; return 1; }
    log "pulled to $(git rev-parse --short HEAD)"
    old_sha="$local_sha"
}

# Prints the files under the given folders that changed since old_sha. tr strips anything
# that would need JSON escaping, so the message cannot produce malformed output.
changed_under() {
    git diff --name-only "$old_sha" HEAD -- "$@" \
        | sed 's|^home/||' \
        | paste -sd', ' - \
        | tr -cd 'A-Za-z0-9._/, -'
}

# A clone nothing loads must not be pulled, or the notice asks for a restart that changes
# nothing. In use means a rule file or CLAUDE.md imports its rules, or its plugin is enabled.
toolkit_in_use() {
    grep -Eqs '^@.*ruben-dev-toolkit/rules/' "$HOME/.claude/CLAUDE.md" "$HOME/.claude/rules/"*.md && return 0
    grep -Eqs '"ruben-dev-toolkit@[^"]*"[[:space:]]*:[[:space:]]*true' "$HOME/.claude/settings.json"
}

# In a function, so bash has read all of it before a pull replaces this very file.
main() {
local message="" old_sha="" changed python_bin candidate

if pull_repo "$repo_dir"; then
    if bash "$repo_dir/scripts/install.sh"; then
        log "installer ok"
        # Name the files the user will notice, not the commit subject.
        changed="$(changed_under home/)"
        if [ -n "$changed" ]; then
            message="Claude config updated: $changed. Restart Claude Code to apply it."
        else
            message="Claude config repo updated (no changes to installed files)."
        fi
    else
        log "installer failed"
    fi
fi

# Optional, see home/skills/ruben-dev-add-toolkit. Claude Code reads the rules and skills
# straight from the clone, so the pull is the whole update.
if [ -d "$toolkit_dir" ] && ! toolkit_in_use; then
    log "toolkit not in use, skipping"
elif [ -d "$toolkit_dir" ] && pull_repo "$toolkit_dir"; then
    changed="$(changed_under rules/ skills/)"
    if [ -n "$changed" ]; then
        message="${message:+$message }Dev toolkit updated: $changed. Restart Claude Code to apply it."
    fi
fi

[ -n "$message" ] || exit 0

# Two channels on purpose. systemMessage is meant for the user but Claude Code only
# surfaces hook output when a hook errors or is slow, so a successful SessionStart hook
# renders nothing. additionalContext is injected into the model's context instead, so
# Claude knows and can tell the user in its first reply.
python_bin=""
for candidate in python3 python; do
    if command -v "$candidate" >/dev/null 2>&1; then python_bin="$candidate"; break; fi
done

if [ -n "$python_bin" ]; then
    "$python_bin" - "$message" <<'EMIT' >&3
import json, sys
message = sys.argv[1]
print(json.dumps({
    "systemMessage": message,
    "hookSpecificOutput": {
        "hookEventName": "SessionStart",
        "additionalContext": (
            f"{message} Tell the user this at the start of your reply, in one short line."
        ),
    },
}))
EMIT
else
    printf '{"systemMessage":"%s"}
' "$message" >&3
fi

log "emitted: $message"

# SessionStart hook output reaches nobody on this client: clean stdout, model context and
# a non-zero exit with stderr were all discarded. So the notice is parked in a file and
# picked up by the UserPromptSubmit hook on the next thing the user types. Tool-shaped
# events do reach the model, which is the whole reason that route exists.
printf '%s
' "$message" > "$HOME/.claude/.claude-config-pending-notice" 2>/dev/null
log "notice parked for the next prompt"

exit 0
}

main
