#
# Description: Git Manager: interactive git workflow helper
#
# Author: Andy Roper <andyroper42@gmail.com>
# URL: https://github.com/andy-roper/roperdot
#

if [[ "$1" == "-?" || "$1" == "-h" || "$1" == "--help" ]]; then
	cat <<EOT
gm: Git Manager: interactive git workflow helper
Usage: gm

Git Manager allows you to select an action to perform on your git repository.
EOT
	exit 0
fi

. "${ROPERDOT_DIR}/source-scripts/input-functions"

[[ -z "$LINES" || "$LINES" -eq 0 ]] && LINES=$(tput lines 2>/dev/null) || true
[[ -z "$LINES" || "$LINES" -eq 0 ]] && LINES=24 # sensible fallback

# Get clipboard command for the current platform
get_clipboard_command() {
    if command -v clip.exe &>/dev/null; then
        echo "clip.exe"
    elif command -v pbcopy &>/dev/null; then
        echo "pbcopy"
    elif command -v xclip &>/dev/null; then
        echo "xclip -selection clipboard"
    elif command -v wl-copy &>/dev/null; then
        echo "wl-copy"
    else
        echo ""  # no clipboard available
    fi
}

# Select a file with gum or fzf (sorted: files before directories, case-insensitive)
# Scoped to current directory and subdirectories
select_file() {
    local prompt="${1:-Select file > }"
    
    # git ls-files already returns paths relative to current directory
    # No need to filter - just use it directly
    local file_list=$(git ls-files | awk -F/ '{
        if (NF == 1) {
            # Top-level files: prefix with "0" for sorting first
            print "0|" tolower($0) "|" $0
        } else {
            # Files in subdirs: prefix with "1" and directory depth
            print "1|" tolower($0) "|" $0
        }
    }' | sort -t'|' -k1,1 -k2,2 | cut -d'|' -f3)
    
    if command -v gum &>/dev/null; then
        local height=$(( LINES * 55 / 100 ))
        echo "$file_list" | gum filter --no-fuzzy --placeholder="$prompt" --height=$height
    else
        echo "$file_list" | fzf --exact --prompt="$prompt" --height=55% --reverse
    fi
}

# Get current branch name
get_current_branch() {
    git rev-parse --abbrev-ref HEAD
}

# Path to the branch-meta file that records each branch's parent
get_meta_file() {
    echo "$(git rev-parse --git-dir)/branch-meta"
}

# Look up the recorded parent of a branch in branch-meta (exact match, no regex)
get_meta_parent() {
    local meta_file=$(get_meta_file)
    [[ -f "$meta_file" ]] || return 0
    awk -v b="$1" 'index($0, b "=") == 1 { print substr($0, length(b) + 2); exit }' "$meta_file"
}

# Record (or replace) the parent of a branch in branch-meta
set_meta_parent() {
    local branch="$1" parent="$2"
    local meta_file=$(get_meta_file)
    local tmp="${meta_file}.tmp.$$"
    if [[ -f "$meta_file" ]]; then
        awk -v b="$branch" 'index($0, b "=") != 1' "$meta_file" > "$tmp" || { rm -f "$tmp"; return 1; }
    else
        : > "$tmp"
    fi
    echo "${branch}=${parent}" >> "$tmp" && mv "$tmp" "$meta_file"
}

# True if a branch exists locally or on origin
branch_exists() {
    git show-ref --verify --quiet "refs/heads/$1" ||
        git show-ref --verify --quiet "refs/remotes/origin/$1"
}

# Get parent branch (the branch this branch was created from).
# Uses the branch-meta entry when present; otherwise asks once and records
# the answer so later operations don't ask again.
get_parent_branch() {
    local current_branch=${1:-$(get_current_branch)}

    local meta_parent=$(get_meta_parent "$current_branch")
    if [[ -n "$meta_parent" ]]; then
        if branch_exists "$meta_parent"; then
            echo "$meta_parent"
            return 0
        fi
        echo "Recorded parent '$meta_parent' of '$current_branch' no longer exists" >&2
    fi

    # Well-known branches first, then alphabetical, excluding the current branch
    local all_branches=$(git branch --format='%(refname:short)' | grep -vxF "$current_branch")
    if [[ -z "$all_branches" ]]; then
        echo "No other branches to choose as parent of '$current_branch'" >&2
        return 1
    fi
    local wk_branches=$(echo "$all_branches" | grep -iE "^(main|master|develop|dev|trunk)$|master" | sort)
    local other_branches=$(echo "$all_branches" | grep -ivE "^(main|master|develop|dev|trunk)$|master" | sort)
    local branch_list=$(printf "%s\n%s" "$wk_branches" "$other_branches" | grep -v '^$')

    local parent
    if command -v gum &>/dev/null; then
        local height=$(( LINES * 55 / 100 ))
        parent=$(echo "$branch_list" | gum choose --header "Select parent branch of $current_branch:" --height=$height)
    else
        parent=$(echo "$branch_list" | fzf --exact --prompt="Select parent branch of $current_branch > " --height=55% --reverse)
    fi
    [[ -z "$parent" ]] && return 1

    if set_meta_parent "$current_branch" "$parent"; then
        echo "Recorded '$parent' as parent of '$current_branch' in branch-meta" >&2
    else
        echo "Warning: could not record parent in branch-meta" >&2
    fi
    echo "$parent"
}

get_default_branch() {
    # Try the remote HEAD pointer first
    local branch
    branch=$(git symbolic-ref refs/remotes/origin/HEAD 2>/dev/null | sed 's@^refs/remotes/origin/@@')

    # Fall back: ask the remote directly (requires network)
    if [[ -z "$branch" ]]; then
        branch=$(git remote show origin 2>/dev/null | awk '/HEAD branch/ {print $NF}')
    fi

    # Last resort: check if master or main exist locally
    if [[ -z "$branch" ]]; then
        branch=$(git branch --format='%(refname:short)' | grep -m1 -E '^(main|master)$')
    fi

    echo "${branch:-master}"  # ultimate fallback
}

# Prompt for commit message
get_commit_message() {
    local branch="$1"
    local message
    if command -v gum &>/dev/null; then
        if ! message=$(gum input --placeholder="Enter commit message (branch is automatically prepended)"); then
            echo "Commit cancelled" >&2
            return 1
        fi
    else
        echo "Enter commit message (branch is automatically prepended):" >&2
        if ! read -r message; then
            echo "Commit cancelled" >&2
            return 1
        fi
    fi
    echo "${branch}: ${message}"
}

# Check if current branch has upstream set
has_upstream() {
    git rev-parse --abbrev-ref --symbolic-full-name @{u} &>/dev/null
}

# Execute a command with logging
execute_command() {
    local command="$1"
    echo "Executing: $command"
    eval "$command"
}

check_ignored_files() {
    # Read directories from GIT_CHECK_DIRS env var (space or colon-separated)
    # e.g., export GIT_CHECK_DIRS="dir1 dir2" or export GIT_CHECK_DIRS="dir1:dir2"
	[[ -n "$GIT_WORKING_DIRS" ]] || return 0

    local check_dirs=()
    # Convert colons to spaces and split into array
    IFS=' :' read -r -A check_dirs <<< "$GIT_WORKING_DIRS" 2>/dev/null || \
    IFS=' :' read -r -a check_dirs <<< "$GIT_WORKING_DIRS"
    
    # Get ignored files with full paths (not just directories)
    local ignored_files=$(git ls-files --others --ignored --exclude-standard 2>/dev/null | \
        grep -v -E '(gen_sdk_hash.properties|AndroidManifest.xml)$' | \
        grep -v -E '\.(class|pyc|log|swp|swo|jar)$' | \
        grep -v -E '(\.gradle|\.idea|\.vscode|target|\.cache|bin|out|\.pytest_cache|__pycache__)/' | \
        grep -v -E '(\.manifest|build|tmp|client)/')
    
    # Filter to specific directories if provided
    if [[ ${#check_dirs[@]} -gt 0 ]]; then
        local filtered=""
        for dir in "${check_dirs[@]}"; do
            filtered+=$(echo "$ignored_files" | grep "^${dir}/")$'\n'
        done
        ignored_files=$(echo "$filtered" | grep -v '^$')
    fi
    
    if [[ -n "$ignored_files" ]]; then
        echo "Warning: The following files would be ignored by .gitignore:" >&2
        echo "$ignored_files" | sed 's/^/  /' >&2
        cat <<-EOT >&2

These files will NOT be included in the commit.
If you want to add them, use: git add -f <filename>

EOT
        local reply
        if [[ -n "$ZSH_VERSION" ]]; then
            read -q "reply?Do you want to continue [y/N]? "
        else
            read -p "Do you want to continue [y/N]? " -n 1 -r reply
        fi
        echo ""
        if [[ ! "$reply" =~ ^[Yy]$ ]]; then
            echo "Operation cancelled." >&2
            return 1
        fi
    fi
    return 0
}

gm_commit() {
    local message="$1"
    git commit -m "$message" && return 0
    # commit failed - only proceed if truly nothing to commit
    git diff --cached --quiet && git diff --quiet && return 0
    return 1
}

gm_add_commit() {
    local message="$1"
    git add . && git commit -m "$message" && return 0
    # commit failed - only proceed if working tree is clean (nothing to commit)
    git diff --cached --quiet && git diff --quiet && return 0
    return 1
}

# Action: Push current directory (add, commit, push)
action_push_current_dir() {
    local branch=$(get_current_branch)
    check_ignored_files || return
    local message=$(get_commit_message "$branch")
    
    if has_upstream; then
        echo "gm_add_commit \"$message\" && git push"
    else
        echo "gm_add_commit \"$message\" && git push -u origin \"$branch\""
    fi
}

# Action: Commit current directory and push (commit, push)
action_commit_current_dir_and_push() {
    local branch=$(get_current_branch)
    check_ignored_files || return
    local message=$(get_commit_message "$branch")
    
    if has_upstream; then
        echo "gm_commit \"$message\" && git push"
    else
        echo "gm_commit \"$message\" && git push -u origin \"$branch\""
    fi
}

# Action: Push all changes (add, commit, push)
action_push_all_changes() {
    local branch=$(get_current_branch)
    check_ignored_files || return
    local message=$(get_commit_message "$branch")
    local repo_root=$(git rev-parse --show-toplevel)
    
    if has_upstream; then
        echo "cd '$repo_root' && gm_add_commit \"$message\" && git push"
    else
        echo "cd '$repo_root' && gm_add_commit \"$message\" && git push -u origin \"$branch\""
    fi
}

# Action: Sync selected changes (add selected files, commit, push)
action_sync_selected_changes() {
    local branch=$(get_current_branch)
    local repo_root=$(git rev-parse --show-toplevel)

    # Get all changed/untracked files relative to repo root
    local changed_files
    changed_files=$(git -C "$repo_root" diff --name-only)
    local untracked_files
    untracked_files=$(git -C "$repo_root" ls-files --others --exclude-standard)
    local all_files
    all_files=$(printf "%s\n%s" "$changed_files" "$untracked_files" | grep -v '^$')

    if [[ -z "$all_files" ]]; then
        echo "Error: No changed files to sync" >&2
        return 1
    fi

    # Multiselect files
    local selected_files
    if command -v gum &>/dev/null; then
        local height=$(( LINES * 55 / 100 ))
        selected_files=$(echo "$all_files" | gum choose --no-limit \
            --header="Select files to sync (space to select, enter to confirm)" \
            --height=$height)
    else
        selected_files=$(echo "$all_files" | fzf --multi \
            --prompt="Select files to sync (tab to select multiple) > " \
            --height=55% --reverse)
    fi

    if [[ -z "$selected_files" ]]; then
        echo "No files selected" >&2
        return 1
    fi

    check_ignored_files || return
    local message=$(get_commit_message "$branch")
    [[ -z "$message" ]] && return 1

    # Build "git add <files>" arg list
    local files_arg
    files_arg=$(echo "$selected_files" | while IFS= read -r f; do printf '%q ' "$repo_root/$f"; done)

    if has_upstream; then
        echo "cd '$repo_root' && git add $files_arg && gm_commit \"$message\" && git push"
    else
        echo "cd '$repo_root' && git add $files_arg && gm_commit \"$message\" && git push -u origin \"$branch\""
    fi
}

# Action: Commit all changes and push (commit, push)
action_commit_all_and_push() {
    local branch=$(get_current_branch)
    check_ignored_files || return
    local message=$(get_commit_message "$branch")
    local repo_root=$(git rev-parse --show-toplevel)

    if has_upstream; then
        echo "cd '$repo_root' && gm_commit \"$message\" && git push"
    else
        echo "cd '$repo_root' && gm_commit \"$message\" && git push -u origin \"$branch\""
    fi
}

# Action: Merge from parent branch
action_merge_from_parent() {
    local parent_branch=$(get_parent_branch)
    
    if [[ -z "$parent_branch" ]]; then
        echo "No parent branch selected" >&2
        return 1
    fi
    
    echo "git fetch && git merge origin/$parent_branch"
}

# Action: Rebase from parent branch
action_rebase_from_parent() {
    local parent_branch=$(get_parent_branch)

    if [[ -z "$parent_branch" ]]; then
        echo "No parent branch selected" >&2
        return 1
    fi

    local current_branch=$(get_current_branch)
    local has_changes=$(git status --porcelain)
    if [[ -n "$has_changes" ]]; then
        echo "Stashing changes in $current_branch" >&2
        echo "Note: do 'git stash pop' once the rebase is complete to restore your changes" >&2
        echo "git stash && git fetch && git rebase origin/$parent_branch"
    else
        echo "git fetch && git rebase origin/$parent_branch"
    fi
}

# Action: Merge current branch to parent
action_merge_to_parent() {
    local current_branch=$(get_current_branch)
    local parent_branch=$(get_parent_branch)
    
    if [[ -z "$parent_branch" ]]; then
        echo "No parent branch selected" >&2
        return 1
    fi
    
    if [[ "$current_branch" = "$parent_branch" ]]; then
        echo "Error: Cannot merge to same branch" >&2
        return 1
    fi
    
    echo "git checkout $parent_branch && git merge $current_branch"
}

# Action: Fetch file from parent branch
action_fetch_file() {
    local parent_branch=$(get_parent_branch)
    
    if [[ -z "$parent_branch" ]]; then
        echo "No parent branch selected" >&2
        return 1
    fi
    
    # Fetch latest from remote
    echo "Fetching from origin..."
    git fetch origin
    
    # Get list of files that differ from origin/parent
    local diff_files=$(git diff --name-only origin/$parent_branch)
    
    if [[ -z "$diff_files" ]]; then
        echo "No files differ from origin/$parent_branch - everything is in sync" >&2
        return 1
    fi
    
    local file
    if command -v gum &>/dev/null; then
        local height=$(( LINES * 55 / 100 ))
        file=$(echo "$diff_files" | gum filter --no-fuzzy --placeholder="Select file to fetch from origin/$parent_branch > " --height=$height)
    else
        file=$(echo "$diff_files" | fzf --exact --prompt="Select file to fetch from origin/$parent_branch > " --height=55% --reverse)
    fi
    
    if [[ -z "$file" ]]; then
        echo "No file selected" >&2
        return 1
    fi
    
    # Prompt for backup/stash/overwrite
    local choice
    if command -v gum &>/dev/null; then
        local height=$(( LINES * 55 / 100 ))
        choice=$(gum choose --header="How to handle local file?" --height=$height \
            "Backup (create timestamped backup)" \
            "Stash (stash local changes)" \
            "Overwrite (replace without backup)")
    else
        choice=$(cat <<EOF | fzf --prompt="How to handle local file? > " --height=55% --reverse
Backup (create timestamped backup)
Stash (stash local changes)
Overwrite (replace without backup)
EOF
)
    fi
    
    if [[ -z "$choice" ]]; then
        echo "No option selected" >&2
        return 1
    fi
    
    # Build gf command based on choice
    case "$choice" in
        "Backup"*)    echo "gf --backup \"$file\"" ;;
        "Stash"*)     echo "gf --stash \"$file\"" ;;
        "Overwrite"*) echo "gf \"$file\"" ;;
    esac
}

# Action: Switch branches
action_switch_branch() {
    local current_branch=$(get_current_branch)
    
    # Get list of local branches, excluding current
    local branches=$(git branch --format='%(refname:short)' | grep -v "^${current_branch}$")
    
    if [[ -z "$branches" ]]; then
        echo "No other branches available" >&2
        return 1
    fi
    
    local selected_branch
    if command -v gum &>/dev/null; then
        local height=$(( LINES * 55 / 100 ))
        selected_branch=$(echo "$branches" | gum filter --no-fuzzy --placeholder="Switch to branch > " --height=$height)
    else
        selected_branch=$(echo "$branches" | fzf --exact --prompt="Switch to branch > " --height=55% --reverse)
    fi
    
    if [[ -z "$selected_branch" ]]; then
        echo "No branch selected" >&2
        return 1
    fi
    
    echo "git checkout $selected_branch && git fetch --all --quiet"
}

# Fetch for "Check out remote branch". On failure, warns and carries on with the
# branches from the last successful fetch. If the failure is git's
# case-insensitive-filesystem error, offers to migrate the repo to reftable.
fetch_for_remote_checkout() {
    local fetch_err
    fetch_err=$(git fetch origin --prune --quiet 2>&1) && return 0

    if ! grep -q "case-insensitive filesystem" <<< "$fetch_err"; then
        echo "$fetch_err" >&2
        echo "Warning: fetch from origin failed; showing branches from the last successful fetch" >&2
        return 0
    fi

    cat >&2 <<'EOF'

The remote has branches whose names differ only by case, which this
filesystem can't store side by side, so the fetch failed.

Git can switch this repository to the 'reftable' format, which stores refs in
a single file and avoids the problem. Note that tools which read the
repository without the git command (some shell prompts and IDEs) may not
support reftable.

Alternatively, skip and run fix-case-refs.sh to exclude the duplicate
spellings from fetches instead.

EOF

    local choice
    if command -v gum &>/dev/null; then
        choice=$(gum choose --header="How do you want to handle this?" \
            "Migrate to reftable and retry" \
            "Skip (use the last fetched branch list)")
    else
        choice=$(printf '%s\n' "Migrate to reftable and retry" "Skip (use the last fetched branch list)" | \
            fzf --prompt="How do you want to handle this? > " --height=55% --reverse)
    fi

    if [[ "$choice" == "Migrate"* ]]; then
        echo "Executing: git refs migrate --ref-format=reftable" >&2
        if git refs migrate --ref-format=reftable >&2; then
            echo "Migrated to reftable. Retrying fetch..." >&2
            if ! git fetch origin --prune --quiet >&2; then
                echo "Warning: fetch still failed; showing branches from the last successful fetch" >&2
            fi
        else
            echo "Warning: migration failed; showing branches from the last successful fetch" >&2
        fi
    else
        echo "Skipped; showing branches from the last successful fetch" >&2
    fi
    return 0
}

# Action: Check out a branch that exists on origin but not locally
action_checkout_remote_branch() {
    echo "Fetching from origin..." >&2
    fetch_for_remote_checkout

    # Remote branches, excluding HEAD, release/* and ones already checked out locally
    local local_branches=$(git for-each-ref --format='%(refname:lstrip=2)' refs/heads)
    local branches=$(git for-each-ref --format='%(refname:lstrip=3)' refs/remotes/origin | \
        grep -vxF HEAD | grep -v '^release/' | \
        grep -vxF -f <(printf '%s\n' "$local_branches") | sort -f)

    if [[ -z "$branches" ]]; then
        echo "No remote branches to check out" >&2
        return 1
    fi

    local selected_branch
    if command -v gum &>/dev/null; then
        local height=$(( LINES * 55 / 100 ))
        selected_branch=$(echo "$branches" | gum filter --placeholder="Check out remote branch > " --height=$height)
    else
        selected_branch=$(echo "$branches" | fzf --exact --prompt="Check out remote branch > " --height=55% --reverse)
    fi

    if [[ -z "$selected_branch" ]]; then
        echo "No branch selected" >&2
        return 1
    fi

    echo "Note: you'll be asked for the parent branch the first time an operation needs it." >&2
    echo "git checkout --track $(printf '%q' "origin/$selected_branch")"
}

# Action: Amend last commit
action_amend_commit() {
    # Check if there are any commits
    if ! git rev-parse HEAD &>/dev/null; then
        echo "Error: No commits to amend" >&2
        return 1
    fi
    
    # Prompt for amend type
    local choice
    if command -v gum &>/dev/null; then
        local height=$(( LINES * 55 / 100 ))
        choice=$(gum choose --header="How to amend?" --height=$height \
            "Keep message (amend without editing)" \
            "Edit message (amend and change message)")
    else
        choice=$(cat <<EOF | fzf --prompt="How to amend? > " --height=55% --reverse
Keep message (amend without editing)
Edit message (amend and change message)
EOF
)
    fi
    
    if [[ -z "$choice" ]]; then
        echo "No option selected" >&2
        return 1
    fi
    
    case "$choice" in
        "Keep message"*) 
            echo "git commit --amend --no-edit" 
            ;;
        "Edit message"*) 
            # Get current commit message and allow editing
            local current_msg=$(git log -1 --pretty=%B)
            local new_message
            
            if command -v gum &>/dev/null; then
                if ! new_message=$(gum input --value="$current_msg" --placeholder="Edit commit message"); then
                    echo "Amend cancelled" >&2
                    return 1
                fi
            elif [[ -n "$ZSH_VERSION" ]]; then
                echo "Edit commit message:" >&2
                new_message="$current_msg"
                vared new_message
            else
                echo "Edit commit message:" >&2
                read -e -i "$current_msg" -r new_message
            fi
            
            if [[ -z "$new_message" ]]; then
                echo "Error: Empty commit message" >&2
                return 1
            fi
            
            echo "git commit --amend -m \"$new_message\""
            ;;
    esac
}

# Create a commit with the message and author of an existing one
# Usage: copy_commit <commit> <tree> <parent> [commit-tree options]
copy_commit() {
    local commit="$1" tree="$2" parent="$3"
    shift 3
    git log -1 --format=%B "$commit" | \
        GIT_AUTHOR_NAME="$(git log -1 --format=%an "$commit")" \
        GIT_AUTHOR_EMAIL="$(git log -1 --format=%ae "$commit")" \
        GIT_AUTHOR_DATE="$(git log -1 --format=%ad --date=raw "$commit")" \
        git commit-tree "$tree" -p "$parent" "$@"
}

# Rebase the current branch onto <base> without its merge commits, collapsing
# <target> and everything newer into one commit. Works purely on git objects:
# the branch, index and working tree aren't touched. Prints the new commit.
# Only commits older than <target> are replayed; the final commit reuses HEAD's
# exact contents, so conflicts already resolved in a merge aren't revisited.
# Usage: linearize_for_squash <base> <target>
linearize_for_squash() {
    local base="$1" target="$2"
    local tip="$base" sign="" commit result tree
    [[ "$(git config --bool commit.gpgsign)" == "true" ]] && sign="-S"

    for commit in $(git rev-list --reverse --topo-order --no-merges "${target}^@" "^$base"); do
        # Requires git 2.40+ for --merge-base
        result=$(git merge-tree --write-tree --name-only --no-messages \
            --merge-base="${commit}^" "$tip" "$commit")
        case $? in
            0)  ;;
            1)
                echo "Error: Rebasing onto the merged parent conflicts at this commit:" >&2
                git log -1 --abbrev=7 --format='  %h  %s' "$commit" >&2
                echo "Conflicting files:" >&2
                echo "$result" | tail -n +2 | sed 's/^/  /' >&2
                echo "Nothing was changed. Squash into that commit or an older one to avoid the conflict." >&2
                return 1
                ;;
            *)
                echo "Error: Could not rebase past the merge commit (requires git 2.40 or later)" >&2
                return 1
                ;;
        esac
        tree=$(echo "$result" | head -n 1)
        # Skip commits whose changes are already in the parent
        [[ "$tree" == "$(git rev-parse "${tip}^{tree}")" ]] && continue
        tip=$(copy_commit "$commit" "$tree" "$tip" $sign) || return 1
    done

    copy_commit "$target" "$(git rev-parse 'HEAD^{tree}')" "$tip" $sign
}

# Action: Squash commits on the current branch into a selected commit
action_squash_commits() {
    local current_branch=$(get_current_branch)

    # Uncommitted changes can be rolled into the squash. If not included,
    # staged changes must be refused since reset --soft would fold them in.
    local include_changes=0
    if [[ -n "$(git status --porcelain)" ]]; then
        if ask_yn_n "Include uncommitted changes in the squash"; then
            include_changes=1
            check_ignored_files || return 1
        elif ! git diff --cached --quiet; then
            echo "Error: You have staged changes that would be folded into the squash." >&2
            echo "Commit or unstage them first, or choose to include them." >&2
            return 1
        fi
    fi

    local parent_branch=$(get_parent_branch)
    if [[ -z "$parent_branch" ]]; then
        echo "No parent branch selected" >&2
        return 1
    fi

    # Only offer commits made on this branch since it forked from its parent
    local parent_ref="origin/$parent_branch"
    git rev-parse --verify -q "${parent_ref}^{commit}" >/dev/null || parent_ref="$parent_branch"
    local base
    if ! base=$(git merge-base "$parent_ref" HEAD 2>/dev/null); then
        echo "Error: $current_branch has no common ancestor with $parent_branch" >&2
        return 1
    fi

    local log_output
    log_output=$(git log --no-merges --abbrev=7 --format='%h  %ad  %s' --date=format:'%Y-%m-%d %H:%M' "${base}..HEAD")
    # Need a commit to squash into, plus something newer (a commit or included changes)
    local min_commits=$(( include_changes ? 1 : 2 ))
    if [[ $(echo "$log_output" | grep -c .) -lt $min_commits ]]; then
        echo "Nothing to squash: $current_branch has too few commits since it forked from $parent_branch" >&2
        return 1
    fi

    local selected
    if command -v gum &>/dev/null; then
        local height=$(( LINES * 55 / 100 ))
        selected=$(echo "$log_output" | gum filter --no-fuzzy --placeholder="Select commit to squash newer commits into > " --height=$height)
    else
        selected=$(echo "$log_output" | fzf --exact --no-sort --reverse --height=55% \
            --prompt="Select commit to squash newer commits into > " \
            --preview="git show --stat --color=always {1}" --preview-window=right:50%)
    fi

    if [[ -z "$selected" ]]; then
        echo "No commit selected" >&2
        return 1
    fi

    local target=$(echo "$selected" | awk '{print $1}')
    local target_full=$(git rev-parse "$target")
    local target_subject=$(git log -1 --format=%s "$target_full")
    # Only this branch's own commits count, not ones merged in from the parent
    local n=$(git rev-list --count --no-merges "${target_full}..HEAD" "^$base")

    if (( n == 0 && ! include_changes )); then
        echo "Nothing to squash: $target is the newest commit" >&2
        return 1
    fi

    # Squashing straight across a merge would flatten the parent's changes into
    # this branch, so rebase onto the parent commit that was last merged in
    local squash_onto="$target_full" rebased=0
    if [[ -n "$(git rev-list --merges -n 1 "${target_full}..HEAD")" ]]; then
        echo "Found a merge commit newer than $target; rebasing onto $parent_branch as part of the squash" >&2
        squash_onto=$(linearize_for_squash "$base" "$target_full") || return 1
        rebased=1
    fi

    # Message: keep the target's, or write a new one (branch prefix added)
    local choice
    if command -v gum &>/dev/null; then
        local height=$(( LINES * 55 / 100 ))
        choice=$(gum choose --header="Commit message for the squashed commit:" --height=$height \
            "Keep message: $target_subject" \
            "Write a new message")
    else
        choice=$(printf '%s\n' "Keep message: $target_subject" "Write a new message" | \
            fzf --prompt="Commit message for the squashed commit > " --height=55% --reverse)
    fi

    local msg_opt
    case "$choice" in
        "Keep message"*)
            msg_opt="--no-edit"
            ;;
        "Write a new message")
            echo "Note: \"$current_branch: \" will be prepended to your message automatically." >&2
            local message
            message=$(get_commit_message "$current_branch") || return 1
            if [[ "$message" == "${current_branch}: " ]]; then
                echo "Error: Empty commit message" >&2
                return 1
            fi
            msg_opt="-m $(printf '%q' "$message")"
            ;;
        *)
            echo "No option selected" >&2
            return 1
            ;;
    esac

    # Rewriting a pushed commit needs a force push
    local push_cmd force_note=""
    if has_upstream; then
        push_cmd="git push --force-with-lease"
        if ! git merge-base --is-ancestor '@{u}' "${squash_onto}^" 2>/dev/null; then
            force_note=" (already pushed: will force-push with --force-with-lease)"
        fi
    else
        push_cmd="git push -u origin \"$current_branch\""
    fi

    local what="$n commit(s)" add_cmd=""
    if (( include_changes )); then
        (( n > 0 )) && what+=" plus uncommitted changes" || what="uncommitted changes"
        add_cmd="git add -A && "
    fi
    if (( rebased )); then
        echo "Commits being combined:" >&2
        git log --no-merges --abbrev=7 --format='  %h  %s' "${target_full}..HEAD" "^$base" >&2
        git log -1 --abbrev=7 --format='  %h  %s' "$target_full" >&2
    fi
    echo "Squashing $what into $target \"$target_subject\"${force_note}" >&2
    ask_yn_n "Proceed with squash" || return 1

    local old_head=$(git rev-parse HEAD)
    local undo="git reset --soft $old_head"
    has_upstream && undo+=" && git push --force-with-lease"

    echo "${add_cmd}git reset --soft $squash_onto && git commit --amend $msg_opt && echo \"To undo: $undo\" && $push_cmd"
}

# Action: Stash changes
action_stash_changes() {
    # Get list of changed and untracked files up front
    local changed_files=$(git diff --name-only)
    local untracked_files=$(git ls-files --others --exclude-standard)
    local all_files=$(printf "%s\n%s" "$changed_files" "$untracked_files" | grep -v '^$')
    
    # Check if there are any changes
    if [[ -z "$all_files" ]]; then
        echo "Error: No changes to stash" >&2
        return 1
    fi

    # Prompt for stash type
    local choice
    if command -v gum &>/dev/null; then
        local height=$(( LINES * 55 / 100 ))
        choice=$(gum choose --header="Stash options" --height=$height \
            "Stash all changes" \
            "Stash specific files")
    else
        choice=$(cat <<EOF | fzf --prompt="Stash options > " --height=55% --reverse
Stash all changes
Stash specific files
EOF
)
    fi
    
    if [[ -z "$choice" ]]; then
        echo "Stash cancelled" >&2
        return 1
    fi
    
    case "$choice" in
        "Stash all changes")
            local stash_message
            if command -v gum &>/dev/null; then
                if ! stash_message=$(gum input --placeholder="Enter stash message (optional, press Esc to skip)"); then
                    echo "Stash cancelled" >&2
                    return 1
                fi
            else
                echo "Enter stash message (optional, press Enter to skip):" >&2
                if ! read -r stash_message; then
                    echo "Stash cancelled" >&2
                    return 1
                fi
            fi
            
            if [[ -n "$stash_message" ]]; then
                echo "git stash push -u -m \"$stash_message\""
            else
                echo "git stash -u"
            fi
            ;;
            
        "Stash specific files")
            # Let user select multiple files
            local selected_files
            if command -v gum &>/dev/null; then
                local height=$(( LINES * 55 / 100 ))
                selected_files=$(echo "$all_files" | gum choose --no-limit --header="Select files to stash (space to select, enter to confirm)" --height=$height)
            else
                selected_files=$(echo "$all_files" | fzf --multi --prompt="Select files to stash (tab to select multiple) > " --height=55% --reverse)
            fi
            
            if [[ -z "$selected_files" ]]; then
                echo "No files selected" >&2
                return 1
            fi
            
            # Get stash message (required for specific files to make sense)
            local stash_message
            if command -v gum &>/dev/null; then
                if ! stash_message=$(gum input --placeholder="Enter stash message"); then
                    echo "Stash cancelled" >&2
                    return 1
                fi
            else
                echo "Enter stash message:" >&2
                if ! read -r stash_message; then
                    echo "Stash cancelled" >&2
                    return 1
                fi
            fi
            
            if [[ -z "$stash_message" ]]; then
                echo "Error: Message required when stashing specific files" >&2
                return 1
            fi
            
            # Build the stash push command with individual files
            local files_arg=$(echo "$selected_files" | tr '\n' ' ')
            echo "git stash push -m \"$stash_message\" -- $files_arg"
            ;;
    esac
}

# Action: Apply or pop stash
action_apply_stash() {
    # Check if there are any stashes
    if ! git stash list &>/dev/null || [[ -z "$(git stash list)" ]]; then
        echo "Error: No stashes available" >&2
        return 1
    fi
    
    # List stashes with fzf
	local stash
	if command -v gum &>/dev/null; then
	    local height=$(( LINES * 55 / 100 ))
	    stash=$(git stash list | gum filter --no-fuzzy --placeholder="Select stash > " --height=$height)
	else
	    stash=$(git stash list | fzf --exact --prompt="Select stash > " --height=55% --reverse --preview="echo {} | cut -d: -f1 | xargs git stash show -p")
	fi
    
    if [[ -z "$stash" ]]; then
        echo "No stash selected" >&2
        return 1
    fi
    
    # Extract stash reference (e.g., stash@{0})
    local stash_ref=$(echo "$stash" | cut -d: -f1)
    
    # Prompt for apply or pop
    local choice
    if command -v gum &>/dev/null; then
        local height=$(( LINES * 55 / 100 ))
        choice=$(gum choose --header="How to restore?" --height=$height \
            "Apply (keep stash in list)" \
            "Pop (remove from list)")
    else
        choice=$(cat <<EOF | fzf --prompt="How to restore? > " --height=55% --reverse
Apply (keep stash in list)
Pop (remove from list)
EOF
)
    fi
    
    if [[ -z "$choice" ]]; then
        echo "No option selected" >&2
        return 1
    fi
    
    case "$choice" in
        "Apply"*) echo "git stash apply $stash_ref" ;;
        "Pop"*)   echo "git stash pop $stash_ref" ;;
    esac
}

# Action: Clear stashes
action_clear_stashes() {
    # Check if there are any stashes
    if ! git stash list &>/dev/null || [[ -z "$(git stash list)" ]]; then
        echo "Error: No stashes to clear" >&2
        return 1
    fi
    
    # Prompt for clear type
    local choice
    if command -v gum &>/dev/null; then
        local height=$(( LINES * 55 / 100 ))
        choice=$(gum choose --header="Clear stashes" --height=$height \
            "Drop specific stash" \
            "Clear all stashes")
    else
        choice=$(cat <<EOF | fzf --prompt="Clear stashes > " --height=55% --reverse
Drop specific stash
Clear all stashes
EOF
)
    fi
    
    if [[ -z "$choice" ]]; then
        echo "No option selected" >&2
        return 1
    fi
    
    case "$choice" in
        "Drop specific"*)
            local stash
            if command -v gum &>/dev/null; then
                local height=$(( LINES * 55 / 100 ))
                stash=$(git stash list | gum filter --no-fuzzy --placeholder="Select stash to drop > " --height=$height)
            else
                stash=$(git stash list | fzf --exact --prompt="Select stash to drop > " --height=55% --reverse)
            fi
            if [[ -z "$stash" ]]; then
                echo "No stash selected" >&2
                return 1
            fi
            local stash_ref=$(echo "$stash" | cut -d: -f1)
            echo "git stash drop $stash_ref"
            ;;
        "Clear all"*)
            echo "git stash clear"
            ;;
    esac
}

# Action: View commit history
action_view_history() {
    # Check if there are any commits
    if ! git log -n 1 &>/dev/null; then
        echo "Error: No commits in repository" >&2
        return 1
    fi

    if command -v gum &>/dev/null; then
        local height=$(( LINES * 55 / 100 ))
    	# Run git log with gum
        git log --graph --color=always --abbrev=7 --format='%C(auto)%h %an %C(blue)%s %C(yellow)%cr' | \
            gum filter --no-fuzzy --placeholder="Commit History > " --height=$height
    else
        local clipboard_cmd=$(get_clipboard_command)
        local copy_key_help=""
        [[ -n "$clipboard_cmd" ]] && copy_key_help=" | ctrl-y: copy SHA"

	    # Build fzf command with keybindings
        local fzf_opts=(
            --ansi --no-sort --reverse --tiebreak=index
            --prompt="Commit History${copy_key_help} > "
            --preview="echo {} | grep -o '[a-f0-9]\{7\}' | head -1 | xargs -I % git show --color=always %"
            --preview-window=right:60%
        )
	    # Add copy keybinding if clipboard is available
        if [[ -n "$clipboard_cmd" ]]; then
        	fzf_opts+=(--bind="ctrl-y:execute-silent(echo {} | grep -o '[a-f0-9]\{7\}' | head -1 | $clipboard_cmd)+abort")
        fi

    	# Run git log with fzf
        git log --graph --color=always --abbrev=7 --format='%C(auto)%h %an %C(blue)%s %C(yellow)%cr' | \
        	fzf "${fzf_opts[@]}"
    fi

    # Return empty command since this is just for viewing
    echo ""
}

# Action: Show file history
action_file_history() {
    # Check if there are any commits
    if ! git log -n 1 &>/dev/null; then
        echo "Error: No commits in repository" >&2
        return 1
    fi

    # Select file
    local file=$(select_file "Select file to view history > ")

    if [[ -z "$file" ]]; then
        echo "No file selected" >&2
        return 1
    fi

    if command -v gum &>/dev/null; then
        local height=$(( LINES * 55 / 100 ))
        git log --follow --color=always --abbrev=7 --format='%C(auto)%h %an %C(blue)%s %C(yellow)%cr' -- "$file" | \
            gum filter --no-fuzzy --placeholder="History for $file > " --height=$height
    else
        local clipboard_cmd=$(get_clipboard_command)
        local copy_key_help=""

        [[ -n "$clipboard_cmd" ]] && copy_key_help=" | ctrl-y: copy SHA"

	    # Build fzf command with keybindings
        local fzf_opts=(
            --ansi --no-sort --reverse --tiebreak=index
            --prompt="History for $file${copy_key_help} > "
            --preview="echo {} | grep -o '[a-f0-9]\{7\}' | head -1 | xargs -I % git show --color=always % -- $file"
            --preview-window=right:60%
        )
        
	    # Add copy keybinding if clipboard is available
        if [[ -n "$clipboard_cmd" ]]; then
        	fzf_opts+=(--bind="ctrl-y:execute-silent(echo {} | grep -o '[a-f0-9]\{7\}' | head -1 | $clipboard_cmd)+abort")
        fi

	    # Show file history with --follow to track renames
        git log --follow --color=always --abbrev=7 --format='%C(auto)%h %an %C(blue)%s %C(yellow)%cr' -- "$file" | \
            fzf "${fzf_opts[@]}"
    fi

    # Return empty command since this is just for viewing
    echo ""
}

# Action: Git blame
action_git_blame() {
    # Check if there are any commits
    if ! git log -n 1 &>/dev/null; then
        echo "Error: No commits in repository" >&2
        return 1
    fi
    
    # Select file
    local file=$(select_file "Select file for blame > ")
    
    if [[ -z "$file" ]]; then
        echo "No file selected" >&2
        return 1
    fi
    
    # Show git blame with color and use less for paging
    echo "git blame --color-lines --color-by-age $file | less -R"
}

# Action: Side-by-side diff of a single file (local vs HEAD or vs parent branch)
action_diff_file() {
    # Check if there are any commits
    if ! git log -n 1 &>/dev/null; then
        echo "Error: No commits in repository" >&2
        return 1
    fi

    # Select file
    local file=$(select_file "Select file to diff > ")

    if [[ -z "$file" ]]; then
        echo "No file selected" >&2
        return 1
    fi

    # select_file returns a path relative to the current directory, but
    # git cat-file/git show need a path relative to the repo root
    local repo_prefix=$(git rev-parse --show-prefix)
    local repo_file="${repo_prefix}${file}"

    # Prompt for comparison target
    local choice
    if command -v gum &>/dev/null; then
        local height=$(( LINES * 55 / 100 ))
        choice=$(gum choose --header="Compare $file against:" --height=$height \
            "Last commit (HEAD)" \
            "Parent branch (origin)")
    else
        choice=$(cat <<EOF | fzf --prompt="Compare $file against: > " --height=55% --reverse
Last commit (HEAD)
Parent branch (origin)
EOF
)
    fi

    if [[ -z "$choice" ]]; then
        echo "No option selected" >&2
        return 1
    fi

    local ref
    case "$choice" in
        "Last commit"*)
            ref="HEAD"
            ;;
        "Parent branch"*)
            local parent_branch=$(get_parent_branch)
            if [[ -z "$parent_branch" ]]; then
                echo "No parent branch selected" >&2
                return 1
            fi
            echo "Fetching from origin..." >&2
            git fetch origin --quiet
            ref="origin/$parent_branch"
            ;;
    esac

    # Make sure the file actually exists at that ref
    if ! git cat-file -e "${ref}:${repo_file}" 2>/dev/null; then
        echo "Error: $file does not exist at $ref" >&2
        return 1
    fi

    # Side-by-side colored diff (requires GNU diffutils >= 3.6 for --color)
    echo "diff -y --color=always -W \"\$(tput cols)\" <(git show ${ref}:\"$repo_file\") \"$file\" | less -R"
}

# Diff the working tree against a fork point, covering committed, uncommitted
# and new (untracked, not ignored) files anywhere in the repo. New files are
# marked intent-to-add in a temporary copy of the index so git diff can see
# them without touching the real staging area.
# Usage: gm_diff_vs_parent <base-commit> full|files|stats
gm_diff_vs_parent() {
    local base="$1" mode="$2"
    local root=$(git rev-parse --show-toplevel)
    local index_file=$(git rev-parse --git-path index)
    local tmp_dir
    tmp_dir=$(mktemp -d) || return 1
    local tmp_index="$tmp_dir/index"

    if [[ -f "$index_file" ]]; then
        cp "$index_file" "$tmp_index"
    else
        GIT_INDEX_FILE="$tmp_index" git -C "$root" read-tree HEAD
    fi
    if ! GIT_INDEX_FILE="$tmp_index" git -C "$root" add -N . 2>"$tmp_dir/err"; then
        cat "$tmp_dir/err" >&2
        echo "Warning: some new files may be missing from this diff" >&2
    fi

    # names: every file that differs from the fork point, in diff order
    # new/changed: the subset with changes that haven't been committed
    GIT_INDEX_FILE="$tmp_index" git -C "$root" diff --name-status "$base" > "$tmp_dir/names"
    GIT_INDEX_FILE="$tmp_index" git -C "$root" diff --no-renames --name-only --diff-filter=A HEAD > "$tmp_dir/new"
    GIT_INDEX_FILE="$tmp_index" git -C "$root" diff --no-renames --name-only HEAD > "$tmp_dir/changed"

    # Turn each entry into "name<tab>marker" (marker may be empty). Renames have
    # two names and are shown as "old => new".
    awk -F'\t' -v new="$tmp_dir/new" -v changed="$tmp_dir/changed" '
        BEGIN {
            while ((getline f < changed) > 0) mark[f] = "  [uncommitted]"
            while ((getline f < new) > 0) mark[f] = "  [new, uncommitted]"
        }
        NF == 3 { print $2 " => " $3 "\t" (mark[$2] mark[$3] != "" ? "  [uncommitted]" : ""); next }
        { print $2 "\t" mark[$2] }' "$tmp_dir/names" > "$tmp_dir/marked"

    if [[ ! -s "$tmp_dir/names" ]]; then
        echo "No differences"
    else
        # Stat lines and "diff --git" headers come out in the same order as
        # the names, so the nth one gets the nth marker
        local cols=$(tput cols 2>/dev/null)
        case "$mode" in
            full)
                GIT_INDEX_FILE="$tmp_index" git -C "$root" diff --color "$base" | \
                    awk -F'\t' -v marked="$tmp_dir/marked" '
                        /^(\033\[[0-9;]*m)*diff --git / { getline line < marked; split(line, p, "\t"); print $0 p[2]; next }
                        { print }' | less -R
                ;;
            files)
                tr -d '\t' < "$tmp_dir/marked"
                ;;
            stats)
                GIT_INDEX_FILE="$tmp_index" git -C "$root" diff --color --stat="$(( ${cols:-80} - 20 ))" "$base" | \
                    awk -v marked="$tmp_dir/marked" '
                        (getline line < marked) > 0 { split(line, p, "\t"); print $0 p[2]; next }
                        { print }'
                ;;
        esac
    fi
    rm -rf "$tmp_dir"
}

# Action: Diff vs parent
action_diff_vs_parent() {
    local current_branch=$(get_current_branch)
    local parent_branch=$(get_parent_branch)
    
    if [[ -z "$parent_branch" ]]; then
        echo "No parent branch selected" >&2
        return 1
    fi

    if [[ "$current_branch" = "$parent_branch" ]]; then
        echo "Error: Cannot diff against same branch" >&2
        return 1
    fi

    # Fork point between this branch and its parent
    local parent_ref="origin/$parent_branch"
    git rev-parse --verify -q "${parent_ref}^{commit}" >/dev/null || parent_ref="$parent_branch"
    local base
    if ! base=$(git merge-base "$parent_ref" HEAD 2>/dev/null); then
        echo "Error: $current_branch has no common ancestor with $parent_branch" >&2
        return 1
    fi
    
    # Prompt for diff type
    local choice
    if command -v gum &>/dev/null; then
        local height=$(( LINES * 55 / 100 ))
        choice=$(gum choose --header="Diff vs $parent_branch" --height=$height \
            "Show full diff" \
            "Show file list only" \
            "Show diff stats")
    else
        choice=$(cat <<EOF | fzf --prompt="Diff vs $parent_branch > " --height=55% --reverse
Show full diff
Show file list only
Show diff stats
EOF
)
    fi
    
    if [[ -z "$choice" ]]; then
        echo "No option selected" >&2
        return 1
    fi
    
    # Diff against the fork point, so only this branch's own changes show
    # (not changes that came in from the parent)
    case "$choice" in
        "Show full diff")      echo "gm_diff_vs_parent $base full" ;;
        "Show file list only") echo "gm_diff_vs_parent $base files" ;;
        "Show diff stats")     echo "gm_diff_vs_parent $base stats" ;;
    esac
}

action_create_branch_from_master() {
    local branch_name
    if command -v gum >/dev/null 2>&1; then
        if ! branch_name=$(gum input --placeholder="Enter branch name"); then
            echo "Branch creation cancelled" >&2
            return 1
        fi
    else
        echo "Enter branch name:" >&2
        if ! read -r branch_name; then
            echo "Creation cancelled" >&2
            return 1
        fi
    fi

    if [[ -n "$branch_name" ]]; then
        local default_branch=$(get_default_branch)
        local old_branch=$(get_current_branch)
        local has_changes=$(git status --porcelain)
        if [[ -n "$has_changes" ]]; then
            echo "Stashing changes in $old_branch" >&2
            echo "Note: do 'git stash pop' on branch $old_branch to restore your changes" >&2
            echo "git stash && git checkout $default_branch && git pull && git checkout -b $branch_name"
        else
            echo "git checkout $default_branch && git pull && git checkout -b $branch_name"
        fi
    fi
}

action_create_branch_from_master_and_push() {
	local branch_name
	if command -v gum >/dev/null 2>&1; then
	    if ! branch_name=$(gum input --placeholder="Enter branch name"); then
	        echo "Branch creation cancelled" >&2
	        return 1
	    fi
	else
		echo "Enter branch name:" >&2
	    if ! read -r branch_name; then
	        echo "Creation cancelled" >&2
	        return 1
	    fi
    fi

    if [[ -n "$branch_name" ]]; then
        local default_branch=$(get_default_branch)
        local old_branch=$(get_current_branch)
        local has_changes=$(git status --porcelain)
        if [[ -n "$has_changes" ]]; then
            echo "Stashing changes in $old_branch" >&2
            echo "Note: do 'git stash pop' on branch $old_branch to restore your changes" >&2
            echo "git stash && git checkout $default_branch && git pull && git checkout -b $branch_name && git push -u origin $branch_name"
        else
            echo "git checkout $default_branch && git pull && git checkout -b $branch_name && git push -u origin $branch_name"
        fi
    fi
}

action_create_branch_from_current() {
    local branch_name
    if command -v gum >/dev/null 2>&1; then
        if ! branch_name=$(gum input --placeholder="Enter branch name"); then
            echo "Branch creation cancelled" >&2
            return 1
        fi
    else
        echo "Enter branch name:" >&2
        if ! read -r branch_name; then
            echo "Creation cancelled" >&2
            return 1
        fi
    fi

    if [[ -n "$branch_name" ]]; then
    	echo "git pull && git checkout -b $branch_name"
    fi
}

action_create_branch_from_current_and_push() {
	local branch_name
	if command -v gum >/dev/null 2>&1; then
	    if ! branch_name=$(gum input --placeholder="Enter branch name"); then
	        echo "Branch creation cancelled" >&2
	        return 1
	    fi
	else
		echo "Enter branch name:" >&2
	    if ! read -r branch_name; then
	        echo "Creation cancelled" >&2
	        return 1
	    fi
    fi

    if [[ -n "$branch_name" ]]; then
    	echo "git pull && git checkout -b $branch_name && git push -u origin $branch_name"
    fi
}

# Action: Delete branch
action_delete_branch() {
    local current_branch=$(get_current_branch)
    
    # Get list of branches excluding current
    local branches=$(git branch --format='%(refname:short)' | grep -v "^${current_branch}$")
    
    if [[ -z "$branches" ]]; then
        echo "No branches available to delete" >&2
        return 1
    fi
    
    local selected_branch
    if command -v gum &>/dev/null; then
        local height=$(( LINES * 55 / 100 ))
        selected_branch=$(echo "$branches" | gum filter --no-fuzzy --placeholder="Select branch to delete > " --height=$height)
    else
        selected_branch=$(echo "$branches" | fzf --exact --prompt="Select branch to delete > " --height=55% --reverse)
    fi
    
    if [[ -z "$selected_branch" ]]; then
        echo "No branch selected" >&2
        return 1
    fi
    
    # Check if branch is merged
    local is_merged=$(git branch --merged | grep "^[* ]*${selected_branch}$")
    
    if [[ -z "$is_merged" ]]; then
        # Branch not merged - warn user
        if command -v gum &>/dev/null; then
            local height=$(( LINES * 55 / 100 ))
            local force_delete=$(gum choose --header="WARNING: Branch '$selected_branch' is not merged!" --height=$height \
                "Force delete anyway" \
                "Cancel")
        else
            local force_delete=$(cat <<EOF | fzf --prompt="WARNING: Branch '$selected_branch' is not merged! > " --height=55% --reverse
Force delete anyway
Cancel
EOF
)
        fi
        
        if [[ "$force_delete" == "Force"* ]]; then
		    if git rev-parse --verify "origin/${selected_branch}" >/dev/null 2>&1; then
		        echo "git branch -D $selected_branch && git push origin --delete $selected_branch"
		    else
		        echo "git branch -D $selected_branch"
		    fi
        else
            echo "Delete cancelled" >&2
            return 1
        fi
    else
        # Branch is merged - safe delete
        ask_yn_n "Confirm deletion of branch" || return 1
        if git rev-parse --verify "origin/${selected_branch}" >/dev/null 2>&1; then
		    echo "git branch -d $selected_branch && git push origin --delete $selected_branch"
		else
		    echo "git branch -d $selected_branch"
		fi
    fi
}

# Action: Cherry-pick commits
action_cherry_pick() {
    local current_branch=$(get_current_branch)
    
    # Get list of all branches excluding current
    local branches=$(git branch --format='%(refname:short)' | grep -v "^${current_branch}$")
    
    if [[ -z "$branches" ]]; then
        echo "No other branches available" >&2
        return 1
    fi
    
    # Select the branch to cherry-pick from
    local target_branch
    if command -v gum &>/dev/null; then
        local height=$(( LINES * 55 / 100 ))
        target_branch=$(echo "$branches" | gum filter --no-fuzzy --placeholder="Select branch to cherry-pick from > " --height=$height)
    else
        target_branch=$(echo "$branches" | fzf --exact --prompt="Select branch to cherry-pick from > " --height=55% --reverse)
    fi
    
    if [[ -z "$target_branch" ]]; then
        echo "No branch selected" >&2
        return 1
    fi

    # View commits specific to that branch
    # We use HEAD..target_branch so we only see commits that aren't already in our current branch
    local log_output
    log_output=$(git log --abbrev=7 --format="%h  %cd  %s" --date=short HEAD.."$target_branch")
    
    if [[ -z "$log_output" ]]; then
        echo "No new commits in $target_branch to cherry-pick (all are already in $current_branch)" >&2
        return 1
    fi

    # Select commits
    local selected_commits
    if command -v gum &>/dev/null; then
        local height=$(( LINES * 55 / 100 ))
        selected_commits=$(echo "$log_output" | gum choose --no-limit --header="Select commits (space to select, enter to confirm)" --height=$height)
    else
        selected_commits=$(echo "$log_output" | fzf --multi --prompt="Select commits (tab to select multiple) > " --height=55% --reverse)
    fi

    if [[ -z "$selected_commits" ]]; then
        echo "No commits selected" >&2
        return 1
    fi

    # Extract the hashes and reverse their order
    # git log is newest-first, but we want to apply them oldest-first to prevent conflicts
    local hashes_arg
    hashes_arg=$(echo "$selected_commits" | awk '{print $1}' | awk '{a[i++]=$0} END {for (j=i-1; j>=0; j--) printf "%s ", a[j]}')

    echo "git cherry-pick $hashes_arg"
}

print_sync_status() {
    has_upstream || return
    local branch=$(get_current_branch)
   
    local master_ref
    if git rev-parse --verify origin/master >/dev/null 2>&1; then
        master_ref="origin/master"
    elif git rev-parse --verify origin/main >/dev/null 2>&1; then
        master_ref="origin/main"
    else
        return
    fi
 
    local upstream=$(git rev-parse --abbrev-ref --symbolic-full-name @{u} 2>/dev/null)
    local ahead
    ahead=$(git rev-list --count "@{u}..HEAD" 2>/dev/null)
    local behind
    behind=$(git rev-list --count "HEAD..${master_ref}" 2>/dev/null)
 
    [[ -z "$ahead" || -z "$behind" ]] && return
    if (( ahead > 0 || behind > 0 )); then
        echo -e "\nSync status for branch '$branch' vs $upstream:"
        (( ahead  > 0 )) && echo "  ↑ $ahead commit(s) ahead  (unpushed)"
        (( behind > 0 )) && echo "  ↓ $behind commit(s) behind master (unmerged)"
    fi
}

# Check if gum or fzf is available
if ! command -v gum &> /dev/null && ! command -v fzf &> /dev/null; then
    echo "Error: gum or fzf is required but neither is installed" >&2
	exit 1
fi

# Check if we're in a git repository
if ! git rev-parse --git-dir > /dev/null 2>&1; then
    echo "Error: Not in a git repository" >&2
	exit 1
fi

repo_root=$(git rev-parse --show-toplevel)
if [[ ! "$repo_root" == *"/roperdot"* ]]; then
	if [[ -z "$GIT_WORKING_DIRS" ]]; then
		cat <<EOT
Warning: GIT_WORKING_DIRS is not set

You should set this environment variable to reference your working directories
so this script can check for new and relevant files that would be ignored by
.gitignore. Directories should be referenced relative to the repository root,
for example:

export GIT_WORKING_DIRS="interfaces/wms/inbound/wms-inbound scmerp-util"
EOT
	else
		echo "Using GIT_WORKING_DIRS: ${GIT_WORKING_DIRS}"
	fi
fi

current_branch=$(get_current_branch)

if [[ "$repo_root" == *"/roperdot"* ]]; then
    admin_options="Squash roperdot commits
Force sync with remote"
else
    admin_options=""
fi

# Menu options
if command -v gum &>/dev/null; then
    height=$(( LINES * 55 / 100 ))
    menu_options=(
    	"Show abbreviated status"
    	"Show full status"
    	"Show log"
    	"Show working directory changes"
        "Diff vs parent branch"
        "View commit history"
        "Show file history"
        "Git blame"
        "Diff file (local vs commit)"
    	"List branches"
        "Switch branches"
        "Check out remote branch"
		"Sync current directory (add, commit, push)"
		"Commit and push current directory (commit, push)"
		"Sync all changes (add, commit, push)"
		"Sync selected changes (add, commit, push)"
		"Commit and push all changes (commit, push)"
        "Amend last commit"
        "Squash commits"
        "Cherry-pick commits"
        "Stash changes"
        "Apply/pop stash"
        "Clear stashes"
        "Merge from parent branch (fetch, merge)"
        "Rebase from parent branch (fetch, rebase)"
        "Merge to parent branch (checkout parent, merge current)"
        "Fetch file from parent branch"
        "Push an empty commit"
        "Create branch from master"
        "Create branch from master and push"
        "Create branch from current"
        "Create branch from current and push"
		"Delete branch"
	)

    # Add admin options if they exist
    if [[ -n "$admin_options" ]]; then
        while IFS= read -r line; do
            [[ -n "$line" ]] && menu_options+=("$line")
        done <<< "$admin_options"
    fi

    action=$(gum filter --no-fuzzy --header="Git Manager (on: $current_branch)" --height=$height "${menu_options[@]}")
else
    action=$(cat <<EOF | fzf --exact --prompt="Git Manager (on: $current_branch) > " --height=55% --reverse
Show abbreviated status
Show full status
Show log
Show working directory changes
Diff vs parent branch
View commit history
Show file history
Git blame
Diff file (local vs commit)
List branches
Switch branches
Check out remote branch
Sync current directory (add, commit, push)
Commit and push current directory (commit, push)
Sync all changes (add, commit, push)
Sync selected changes (add, commit, push)
Commit and push all changes (commit, push)
Amend last commit
Squash commits
Cherry-pick commits
Stash changes
Apply/pop stash
Clear stashes
Merge from parent branch (fetch, merge)
Rebase from parent branch (fetch, rebase)
Merge to parent branch (checkout parent, merge current)
Fetch file from parent branch
Push an empty commit
Create branch from master
Create branch from master and push
Create branch from current
Create branch from current and push
Delete branch${admin_options:+
${admin_options}}
EOF
)
fi

command=""
case "$action" in
	"Show abbreviated status"*)
		command=git-status
		;;
    "Show full status"*)
        command="git status"
        ;;
    "Show log"*)
        command="git log --oneline --graph --decorate --all"
        ;;
    "Show working directory changes"*)
		command="git diff"
		;;
    "Diff vs"*)
        command=$(action_diff_vs_parent)
        ;;
    "View commit history"*)
        command=$(action_view_history)
        ;;
    "Show file history"*)
        command=$(action_file_history)
        ;;
    "Git blame"*)
        command=$(action_git_blame)
        ;;
    "Diff file"*)
        command=$(action_diff_file)
        ;;
    "List branches"*)
        command="git branch -a"
        ;;
    "Switch branches"*)
        command=$(action_switch_branch)
        ;;
    "Check out remote branch"*)
        command=$(action_checkout_remote_branch)
        ;;
    "Sync current"*)
        command=$(action_push_current_dir)
        ;;
    "Commit and push current"*)
        command=$(action_commit_current_dir_and_push)
        ;;
    "Sync all"*)
        command=$(action_push_all_changes)
        ;;
    "Sync selected"*)
        command=$(action_sync_selected_changes)
        ;;
    "Commit and push all"*)
        command=$(action_commit_all_and_push)
        ;;
    "Amend last commit"*)
        command=$(action_amend_commit)
        ;;
    "Cherry-pick commits"*)
        command=$(action_cherry_pick)
        ;;
    "Stash changes"*)
        command=$(action_stash_changes)
        ;;
    "Apply/pop stash"*)
        command=$(action_apply_stash)
        ;;
    "Clear stashes"*)
        command=$(action_clear_stashes)
        ;;
    "Merge from"*)
        command=$(action_merge_from_parent)
        ;;
    "Rebase from"*)
        command=$(action_rebase_from_parent)
        ;;
    "Merge to"*)
        command=$(action_merge_to_parent)
        ;;
    "Fetch file"*)
        command=$(action_fetch_file)
        ;;
    "Push an empty commit"*)
		command="git commit --allow-empty -m \"Retry\" && git push"
		;;
    "Create branch from master")
		command=$(action_create_branch_from_master)
		;;
    "Create branch from master and push")
		command=$(action_create_branch_from_master_and_push)
		;;
    "Create branch from current")
		command=$(action_create_branch_from_current)
		;;
    "Create branch from current and push")
		command=$(action_create_branch_from_current_and_push)
		;;
    "Delete branch"*)
        command=$(action_delete_branch)
        ;;
    "Force sync with remote")
        if ask_yn_n "Discard local changes and replace with remote"; then
        	command="git fetch origin && git reset --hard origin/main"
        else
        	echo "Aborting update"
        	exit 0
        fi
        ;;
    "Squash commits")
        command=$(action_squash_commits)
        ;;
    "Squash roperdot commits")
#		command="cd ~/roperdot && git add . && git commit -m \"Fix\" && git rebase -i HEAD~2 && git push --force-with-lease"
		command="cd ~/roperdot && git add . && git commit --amend --no-edit && git push --force-with-lease"
		;;
    *)
        echo "No action selected" >&2
        exit 0
        ;;
esac

[[ -n "$command" ]] && execute_command "$command"

# After any action, report ahead/behind status if relevant
print_sync_status
