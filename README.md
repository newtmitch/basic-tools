# Headless Debian provisioning

`install-debian.sh` provisions Mitch's shell and tmux setup on a headless Debian 12 (Bookworm) or Debian 13 (Trixie) SSH host on arm64 or amd64. Copy the standalone Bash script to the Debian host and run it as the account that will use the tools.

```bash
bash install-debian.sh --help
bash install-debian.sh
bash install-debian.sh --set-shell --with-tmuxinator
```

The account needs a writable home, working Debian APT sources, HTTPS access to GitHub, and noninteractive sudo. If your sudo policy uses cached authentication, run `sudo -v` in the same session before invoking the installer. Privileged commands install packages, create the `fd` alias if needed, and change the account's shell if requested.

## Defaults and options

- Uses APT for CA certificates, curl, wget, rsync, Git, Git LFS, GitHub CLI, OpenSSH client tools, tmux, Zsh, Neovim, ripgrep, fd-find, `lsd` for the listing aliases, and `procps` for the tmux binding that checks the process in the active pane. It installs missing packages without APT recommendations. A complete rerun skips APT unless you request an upgrade. Package versions follow your configured APT sources.
- Debian ships `fd-find` as `fdfind`. The installer creates `/usr/local/bin/fd → /usr/bin/fdfind` when `fd` is absent and the destination is free.
- Installs `.zshrc`, `.tmux.conf`, `.config/p10k.zsh`, and `.config/starship.toml` byte for byte from the selected dotfiles commit. The repo controls aliases, plugins, prompt initialization, and tmux bindings. The current `.zshrc` uses both Oh My Zsh's Powerlevel10k theme and Starship's Zsh initialization. [Dotfiles on main](https://github.com/newtmitch/dotfiles/tree/main)
- Places Oh My Zsh at `~/.oh-my-zsh` and Powerlevel10k at `~/.config/oh-my-zsh/themes/powerlevel10k`, using symlinks to versioned checkouts on fresh installs. Existing usable framework directories are reused. Debian 13 installs Starship through APT without recommended fonts. Debian 12 uses a SHA-256-verified upstream Linux release for the matching architecture. Powerlevel10k can download `gitstatusd` on first interactive startup. The SSH client supplies fonts for the configured glyphs. [Trixie Starship](https://packages.debian.org/trixie/starship) · [Starship releases](https://github.com/starship/starship/releases/tag/v1.27.0)
- Installs `.zshrc` under `${ZDOTDIR:-$HOME}`, `p10k.zsh` at the `~/.config/p10k.zsh` path referenced by the current `.zshrc`, and `starship.toml` under `${XDG_CONFIG_HOME:-$HOME/.config}`. It uses `~/.tmux.conf` by default and honors an existing tmux config in an XDG location for conflict detection. The current tmux file's reload binding targets `~/.tmux.conf`. Open a fresh tmux server to pick up the new settings.
- Files that still match the last installed content update automatically. Local edits and pre-existing conflicts are preserved and reported. `--backup-and-replace` saves conflicts beside their original paths as `<path>.backup.<suffix>`. Symlink backups preserve their targets. Existing files with identical content are recorded without replacement. Export `ZDOTDIR` before running if your Zsh startup redirects it.
- Resolves the dotfiles' `main` branch on every default run and downloads new commits as needed. Pass `--dotfiles-revision SHA` with a full 40-character commit SHA to replay a specific revision. If that checkout and both framework checkouts are already cached, a pinned rerun can work without GitHub access.
- `--set-shell` activates this Zsh setup for future SSH logins. You can try it from Bash with `zsh` first.
- `--with-tmuxinator` installs Debian's tmuxinator package, including Zsh completion. The package adds Ruby. [Bookworm file list](https://packages.debian.org/bookworm/all/tmuxinator/filelist) · [Trixie file list](https://packages.debian.org/trixie/all/tmuxinator/filelist)
- `--full-upgrade` runs `apt-get full-upgrade` before ensuring the requested tools are installed. This can remove packages. Use the option within your normal maintenance window.

If APT or a GitHub lookup or fetch fails, resolve the reported error and rerun the same command. Completed package installations, cached checkouts, and matching user files are reused. For dpkg conffile prompts, APT uses the default action when available and keeps the existing file otherwise.

## Differences from the previous installer

- Debian's packaged Neovim is 0.7.2 on Bookworm and 0.10.4 on Trixie. Current Kickstart targets a newer Neovim with an external Tree-sitter CLI, so this script provisions the editor without Kickstart, plugin bootstrap, compilers, or a language toolchain. An existing Kickstart configuration may require a newer Neovim already on your PATH. [Bookworm Neovim](https://packages.debian.org/bookworm/neovim) · [Trixie Neovim](https://packages.debian.org/trixie/neovim) · [Kickstart requirements](https://github.com/nvim-lua/kickstart.nvim#installation) · [Tree-sitter requirements](https://github.com/nvim-treesitter/nvim-treesitter#requirements)
- Debian supplies `gh` through the host's APT sources. Older Debian releases carry older CLI versions. The installer leaves existing APT source and keyring files in place, including any created by the previous installer. [Bookworm GitHub CLI](https://packages.debian.org/bookworm/gh) · [Trixie GitHub CLI](https://packages.debian.org/trixie/gh)
- Platform-specific commands in deployed dotfiles retain their upstream behavior. The current tmux copy-mode bindings call macOS `pbcopy` when invoked, which requires a Linux-compatible binding to be configured in the dotfiles for Debian clipboard copying. The current `bfg` alias points to a JAR on the Mac. macOS application configs and project-specific tmuxinator layouts remain in the checkout. [Dotfiles on main](https://github.com/newtmitch/dotfiles/tree/main)
- The installer caches each revision under `~/.local/share/debian-provision`. Oh My Zsh and Powerlevel10k have separate version pins near the top of `install-debian.sh`. A default run updates the personal profile from dotfiles `main` without updating those frameworks.

## Manual Docker testing

The `integration` target starts from a minimal Debian image with a regular passwordless-sudo user. It opens a Bash login shell with the installer in the home directory. Choose `bookworm` or `trixie` for `DEBIAN_RELEASE` and `linux/arm64` or `linux/amd64` for the platform.

```bash
docker build -f dockerfile --target integration --platform linux/arm64 \
  --build-arg DEBIAN_RELEASE=trixie -t debian-provision-test .
docker run --rm -it --platform linux/arm64 debian-provision-test
```

Inside the container, run `bash install-debian.sh`, then start `zsh` to check the prompt and aliases. Exit Zsh and rerun the installer in the same container to check idempotency. Use the separate lint target for Bash syntax and ShellCheck.

```bash
docker build -f dockerfile --target lint .
```

## OptiPlex reproduction

The `optiplex` target uses Debian 13.8 on AMD64. It recreates the UID/GID 1000 Bash account, `en_US.UTF-8`, `screen-256color`, and stock home files. It starts with the same provisioning tools already installed on the OptiPlex, including Git, the OpenSSH client, and tmux. It also includes `apt-listchanges`, `apt-utils`, and the Debian stable, updates, security, and backports repositories.

```bash
docker build -f dockerfile --platform linux/amd64 --target optiplex \
  -t debian-optiplex-test .
docker run --rm -it --platform linux/amd64 -e TERM=screen-256color \
  debian-optiplex-test
```

The container opens a Bash login shell as the test user, with `install-debian.sh` in the home directory. Run these commands inside the container when you are ready to provision it.

```bash
sudo -v
bash install-debian.sh
```

Enter `container-test-only` at the sudo prompt. Run the installer again in the same container if you want to check idempotency. Exiting the shell discards the container.

The fixture uses live Debian mirrors, so package versions may advance. Its scope is the installer-facing userspace. Docker CE, Incus, their repositories, systemd boot, the SSH daemon, the OptiPlex kernel and firmware, and host configuration contents are outside the fixture.
