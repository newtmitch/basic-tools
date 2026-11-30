#!/bin/bash
# Provision a headless Debian 12 or 13 system. Run with Bash as your SSH user.
if [ -z "${BASH_VERSION:-}" ]; then
    printf 'Run this script with Bash: bash install-debian.sh\n' >&2
    exit 2
fi
set -Eeuo pipefail

usage() {
    cat <<'USAGE'
Usage: bash install-debian.sh [options]

  --backup-and-replace  Back up and replace conflicting Zsh, prompt and tmux configs.
  --dotfiles-revision SHA
                        Use a specific dotfiles commit. Default: latest main.
  --set-shell           Change this user's login shell to Zsh.
  --with-tmuxinator     Install Debian's tmuxinator package and its completion.
  --full-upgrade        Run apt-get full-upgrade, which may remove packages.
  -h, --help            Show this help.

Run as a non-root Debian 12 or 13 user with noninteractive sudo.
Local config edits are preserved. Files still matching the last install are updated.
USAGE
}

log() { printf '[debian] %s\n' "$*"; }
warn() { printf '[debian] WARNING: %s\n' "$*" >&2; }
die() { printf '[debian] ERROR: %s\n' "$*" >&2; exit 1; }

backup_and_replace=false
set_shell=false
with_tmuxinator=false
full_upgrade=false
dotfiles_revision=
stage=
state_stage=
step=prerequisites
readonly DOTFILES_URL=https://github.com/newtmitch/dotfiles.git
readonly OH_MY_ZSH_REV=6aa16696d508f368586c5dc215b0f73a41d9ff16
readonly POWERLEVEL10K_REV=50a35cc8d9f1488d18fb8aea6cddcfc31189cc9f
readonly STARSHIP_VERSION=1.27.0

while (($#)); do
    case "$1" in
        --backup-and-replace) backup_and_replace=true ;;
        --dotfiles-revision)
            [[ ${2:-} =~ ^[[:xdigit:]]{40}$ ]] ||
                die '--dotfiles-revision requires a full 40-character Git commit SHA.'
            dotfiles_revision=${2,,}
            shift
            ;;
        --set-shell) set_shell=true ;;
        --with-tmuxinator) with_tmuxinator=true ;;
        --full-upgrade) full_upgrade=true ;;
        -h|--help) usage; exit 0 ;;
        *) printf 'Unknown option: %s\n' "$1" >&2; usage >&2; exit 2 ;;
    esac
    shift
done

trap 'status=$?; printf "[debian] ERROR: %s failed on line %s (status %s): %s\n" "$step" "$LINENO" "$status" "$BASH_COMMAND" >&2; exit "$status"' ERR
trap 'if [[ -n $stage ]]; then rm -rf -- "$stage"; fi
      if [[ -n $state_stage ]]; then rm -f -- "$state_stage"; fi' EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

check_prerequisites() {
    ((EUID != 0)) || die 'Run as your non-root SSH user, using sudo for privileged steps.'
    [[ -r /etc/os-release ]] || die 'Cannot identify the OS from /etc/os-release.'
    # shellcheck source=/dev/null
    source /etc/os-release
    case "${ID:-}:${VERSION_ID:-}" in
        debian:12|debian:13) ;;
        *) die "Unsupported OS: ${PRETTY_NAME:-unknown}. Use Debian 12 or 13." ;;
    esac

    local tool architecture account uid account_home target xdg_config
    for tool in sudo apt-get dpkg dpkg-query getent flock; do
        command -v "$tool" >/dev/null || die "Missing prerequisite: $tool."
    done
    architecture=$(dpkg --print-architecture)
    case "$architecture" in
        arm64|amd64) ;;
        *) die "Unsupported Debian architecture: $architecture. Use arm64 or amd64." ;;
    esac

    account=$(getent passwd "$EUID") || die "Cannot resolve user ID $EUID."
    IFS=: read -r account_name _ uid _ _ account_home account_shell <<< "$account"
    [[ $uid == "$EUID" && ${HOME:-} == /* && $HOME == "$account_home" &&
        -d $HOME && -O $HOME && -w $HOME ]] ||
        die 'HOME must match the account database and be owned and writable by the current user.'
    zsh_dir=${ZDOTDIR:-$HOME}
    [[ $zsh_dir == /* && -d $zsh_dir && -O $zsh_dir && -w $zsh_dir ]] ||
        die 'ZDOTDIR must be an existing absolute directory owned and writable by the current user.'
    xdg_config=${XDG_CONFIG_HOME:-$HOME/.config}
    [[ $xdg_config == /* ]] || xdg_config=$HOME/.config
    # The upstream .zshrc sources this exact path.
    p10k_config=$HOME/.config/p10k.zsh
    starship_config=$xdg_config/starship.toml
    tmux_config=$HOME/.tmux.conf
    if [[ ! -e $tmux_config && ! -L $tmux_config ]]; then
        # Use an existing XDG config rather than introducing a second file.
        for target in "$xdg_config/tmux/tmux.conf" "$HOME/.config/tmux/tmux.conf"; do
            if [[ -e $target || -L $target ]]; then
                tmux_config=$target
                break
            fi
        done
    fi
    if "$backup_and_replace"; then
        for target in "$zsh_dir/.zshrc" "$p10k_config" "$starship_config" "$tmux_config"; do
            if [[ -e $target && ! -L $target && ! -f $target ]]; then
                die "Cannot back up and replace $target because it is not a regular file or symlink."
            fi
            if [[ -d ${target%/*} && ! -w ${target%/*} ]]; then
                die "Cannot write configuration directory: ${target%/*}."
            fi
        done
    fi

    sudo -n -- /usr/bin/true ||
        die 'Noninteractive sudo is required. Run sudo -v first if your sudo policy uses cached credentials.'
    log "Debian $VERSION_ID ($architecture), user $account_name"
}

apt_get() {
    sudo -n -- /usr/bin/env DEBIAN_FRONTEND=noninteractive /usr/bin/apt-get \
        -o Dpkg::Options::=--force-confdef -o Dpkg::Options::=--force-confold \
        -o DPkg::Lock::Timeout=60 "$@"
}

install_system_packages() {
    local package status
    local -a packages=(ca-certificates curl fd-find gh git git-lfs lsd neovim openssh-client procps ripgrep rsync tmux wget zsh)
    local -a missing=()
    if [[ $VERSION_ID == 13 ]]; then
        packages+=(starship)
    fi
    if "$with_tmuxinator"; then
        packages+=(tmuxinator)
    fi

    for package in "${packages[@]}"; do
        status=$(dpkg-query -W -f='${db:Status-Status}' "$package" 2>/dev/null) || status=
        if [[ $status != installed ]]; then
            missing+=("$package")
        fi
    done
    if (("${#missing[@]}" == 0)) && ! "$full_upgrade"; then
        log 'APT packages already installed.'
        return
    fi

    step='APT package index refresh (check configured repositories and network access)'
    log 'Refreshing APT package indexes.'
    apt_get -o APT::Update::Error-Mode=any update
    if "$full_upgrade"; then
        step='APT full upgrade (resolve the APT error and rerun)'
        log 'Running the requested full upgrade.'
        apt_get -y full-upgrade
        # A full upgrade can remove packages. Reassert the requested toolset.
        missing=("${packages[@]}")
    fi
    step='APT package installation (resolve the APT error and rerun)'
    log "Ensuring APT packages are installed: ${missing[*]}"
    apt_get install -y --no-install-recommends "${missing[@]}"
}

configure_fd() {
    local link=/usr/local/bin/fd
    step='fd command setup'
    if command -v fd >/dev/null; then
        return
    fi
    if [[ -e $link || -L $link ]]; then
        warn "Preserving $link. Use fdfind if fd is unavailable."
        return
    fi
    if ! sudo -n -- /usr/bin/ln -sT -- /usr/bin/fdfind "$link"; then
        # Another account may have installed the alias since the check.
        [[ $(readlink -- "$link") == /usr/bin/fdfind ]] ||
            die "Could not create $link. Check the path and sudo policy, or use fdfind."
    fi
}

install_starship() {
    # Trixie ships Starship in APT. Bookworm uses a verified upstream binary.
    if [[ $VERSION_ID == 13 ]] || command -v starship >/dev/null; then
        return
    fi
    local asset_arch expected_digest archive actual_digest
    case "$(dpkg --print-architecture)" in
        amd64)
            asset_arch=x86_64
            expected_digest=10c8eb4cb3b761d9bf59ea828444c2dab36c900b7d69a69e08814b286969df89
            ;;
        arm64)
            asset_arch=aarch64
            expected_digest=341f5cbf24699fa0b27ec88965ad25f862ea09e15d35a543fd6ffdff1d2aa00d
            ;;
    esac
    archive=starship-$asset_arch-unknown-linux-musl.tar.gz
    step='installing Starship (check GitHub release access and rerun)'
    log "Installing Starship $STARSHIP_VERSION."
    stage=$(mktemp -d)
    curl -fsSL --retry 3 -o "$stage/$archive" \
        "https://github.com/starship/starship/releases/download/v$STARSHIP_VERSION/$archive"
    actual_digest=$(sha256sum < "$stage/$archive")
    [[ ${actual_digest%% *} == "$expected_digest" ]] || die "Checksum mismatch for $archive."
    tar -xzf "$stage/$archive" -C "$stage" starship
    sudo -n -- /usr/bin/install -m 0755 "$stage/starship" /usr/local/bin/starship
    rm -rf -- "$stage"
    stage=
}

remember_config() {
    local state_file=$1 digest=$2
    if [[ -f $state_file ]] && [[ $(<"$state_file") == "$digest" ]]; then
        return
    fi
    state_stage=$(mktemp -- "${state_file%/*}/.digest.XXXXXXXX")
    printf '%s\n' "$digest" > "$state_stage"
    mv -fT -- "$state_stage" "$state_file"
    state_stage=
}

install_config() {
    local target=$1 state_dir=$2 checkout=$3 git_path=$4
    local backup target_key state_file digest
    local record_state=true
    step="configuration for $target"
    if [[ ( -e $target || -L $target ) && ! -w ${target%/*} ]] && ! "$backup_and_replace"; then
        warn "Preserving $target because its directory is not writable."
        return
    fi
    stage=$(mktemp -d -- "${target%/*}/.debian-provision.XXXXXXXX")
    git -C "$checkout" show "HEAD:$git_path" > "$stage/config"
    chmod 0644 "$stage/config"
    digest=$(sha256sum < "$stage/config")
    target_key=$(printf '%s' "$target" | sha256sum)
    state_file=$state_dir/${target_key%% *}

    if [[ -e $target || -L $target ]]; then
        if [[ -f $target && ! -L $target ]] && cmp -s -- "$stage/config" "$target"; then
            log "Already configured: $target"
        elif [[ -f $target && ! -L $target && -O $target && -f $state_file ]] &&
            [[ $(sha256sum < "$target") == "$(<"$state_file")" ]]; then
            chmod --reference="$target" "$stage/config"
            mv -fT -- "$stage/config" "$target"
            log "Updated $target from the dotfiles."
        elif "$backup_and_replace"; then
            [[ -f $target || -L $target ]] || die "Unsupported configuration path: $target."
            backup="$target.backup.${stage##*.}"
            cp -aT -- "$target" "$stage/original"
            # Keep the backup beside the original so relative symlinks still resolve.
            ln -PT -- "$stage/original" "$backup"
            log "Backed up $target to $backup."
            mv -fT -- "$stage/config" "$target"
        else
            warn "Preserving $target. Use --backup-and-replace to install the SSH defaults."
            record_state=false
        fi
    else
        # A hard link publishes the complete file without clobbering a path
        # created since the existence check.
        ln -T -- "$stage/config" "$target"
        log "Installed $target."
    fi
    if "$record_state"; then
        remember_config "$state_file" "$digest"
    fi
    rm -rf -- "$stage"
    stage=
}

checkout_revision() {
    local url=$1 revision=$2 destination=$3
    step="fetching ${destination##*/} (check GitHub connectivity and rerun)"
    if [[ -e $destination || -L $destination ]]; then
        if [[ $(git -C "$destination" rev-parse --verify HEAD 2>/dev/null) != "$revision" ]]; then
            die "Unexpected checkout at $destination. Move it aside to restore the pinned copy."
        fi
        return
    fi
    log "Fetching ${destination##*/}."
    stage=$(mktemp -d -- "${destination%/*}/.checkout.XXXXXXXX")
    git init --quiet "$stage/repo"
    git -C "$stage/repo" remote add origin "$url"
    GIT_TERMINAL_PROMPT=0 git -C "$stage/repo" fetch --quiet --depth=1 origin "$revision"
    git -C "$stage/repo" checkout --quiet --detach "$revision"
    mv -T -- "$stage/repo" "$destination"
    rmdir -- "$stage"
    stage=
}

link_framework() {
    local url=$1 revision=$2 checkout=$3 destination=$4 entry=$5
    step="preparing framework at $destination"
    if [[ -r $destination/$entry ]]; then
        return
    fi
    if [[ -e $destination || -L $destination ]]; then
        die "Incomplete framework at $destination. Move it aside and rerun to provision it."
    fi
    checkout_revision "$url" "$revision" "$checkout"
    step="linking framework at $destination"
    mkdir -p -- "${destination%/*}"
    ln -sT -- "$checkout" "$destination"
}

configure_user() {
    local data_dir=$HOME/.local/share/debian-provision
    local state_dir=$data_dir/config-state
    local revision=$dotfiles_revision dotfiles

    if [[ -z $revision ]]; then
        step='resolving dotfiles main (check GitHub connectivity and rerun)'
        revision=$(GIT_TERMINAL_PROMPT=0 git ls-remote --exit-code "$DOTFILES_URL" refs/heads/main | cut -f1)
        [[ $revision =~ ^[[:xdigit:]]{40}$ ]] || die 'Could not resolve a commit SHA for dotfiles main.'
        log "Using dotfiles main at $revision."
    else
        log "Using dotfiles revision $revision."
    fi
    dotfiles=$data_dir/dotfiles-$revision

    step='creating personal configuration directories'
    mkdir -p -- "$state_dir" "${p10k_config%/*}" "${starship_config%/*}"
    checkout_revision "$DOTFILES_URL" "$revision" "$dotfiles"

    link_framework https://github.com/ohmyzsh/ohmyzsh.git "$OH_MY_ZSH_REV" \
        "$data_dir/oh-my-zsh-$OH_MY_ZSH_REV" "$HOME/.oh-my-zsh" oh-my-zsh.sh
    link_framework https://github.com/romkatv/powerlevel10k.git "$POWERLEVEL10K_REV" \
        "$data_dir/powerlevel10k-$POWERLEVEL10K_REV" \
        "$HOME/.config/oh-my-zsh/themes/powerlevel10k" powerlevel10k.zsh-theme

    install_config "$p10k_config" "$state_dir" "$dotfiles" .config/p10k.zsh
    install_config "$starship_config" "$state_dir" "$dotfiles" .config/starship.toml
    install_config "$zsh_dir/.zshrc" "$state_dir" "$dotfiles" .zshrc
    install_config "$tmux_config" "$state_dir" "$dotfiles" .tmux.conf

    if "$set_shell" && [[ $account_shell != /usr/bin/zsh ]]; then
        step='login shell change'
        if [[ ! -x /usr/bin/zsh ]] || ! grep -Fxq /usr/bin/zsh /etc/shells; then
            die 'Cannot change the login shell because /usr/bin/zsh is not registered in /etc/shells.'
        fi
        sudo -n -- /usr/sbin/usermod --shell /usr/bin/zsh "$account_name"
        log 'Login shell set to Zsh for future sessions.'
    fi
}

check_prerequisites
# Lock the home directory inode without creating a persistent lock file.
exec {home_lock}<"$HOME"
flock -n "$home_lock" || die "Cannot lock $HOME. Check for another installer run or retry on a filesystem that supports flock."

install_system_packages
configure_fd
install_starship
configure_user
log 'Provisioning complete.'
