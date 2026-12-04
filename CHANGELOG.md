# Changelog

All notable changes to acage are listed here. Versions follow
[semantic versioning](https://semver.org/); until 1.0.0, minor versions may
change behaviour.

## [Unreleased]

### Added

- **Project mode.** `acage` with no command inside a git repository makes (or
  reuses) one cage for that project, with no questions: it copies the
  committed code in (uncommitted and untracked files, such as a gitignored
  `.env`, stay on the host), installs npm dependencies, starts the `dev`
  script with a live preview forwarded to `localhost`, and opens Claude in the
  project folder, continuing its last session. `acage URL` clones the
  repository on the host first. Project cages use libvirt, or
  qemu where libvirt isn't usable.
- `acage pull`: fetches the agent's commits into branch `acage/NAME` for
  review, without merging. The fetch checks every object, follows no
  submodules and takes no tags. `acage preview` reopens the preview and
  `acage status` shows the cage, its dev server and any unpulled commits.
- Commands given a VM name use the backend that VM was created on, so
  `--backend` is no longer needed after creating a VM on qemu.
- Every cage allows SSH port forwarding from your computer into its own
  localhost (for the preview), for the agent account only. Reverse forwards
  and forwards to other addresses are still refused.

- `acage paste [NAME]`: copies the image on your clipboard into the agent's
  `~/pastes` and puts its path on the clipboard, so you can hand a screenshot
  to the agent, which can't read your clipboard from the cage. Made to bind to
  a key, reporting through a desktop notification when run without a terminal.
  Needs `wl-clipboard` on Wayland or `xclip` on X11.
- `-v`/`--verbose`: print each command acage runs, and show cloud-init's
  progress and the tail of its log during first boot instead of waiting
  silently.
- `acage uninstall`: removes every VM and all of acage's data (SSH key, config
  entries, host keys, image cache, settings and pool directory). It never
  removes packages.
- `install` and `create` check all required host tools up front and report
  every missing one at once, with a single `apt`/`pacman` install command,
  instead of failing one tool at a time.
- `acage bake`: pre-build a reusable "golden" image with the packages and the
  chosen harness already installed, so later `create`s for the same harness set
  skip the apk/npm work (about 15 seconds faster per VM). The bake provisions
  once in a throwaway VM, strips its per-instance identity (host keys,
  machine-id) so every cage stays unique, and `create` uses the golden image
  automatically when one is cached for that harness set.
- `acage quick [name]`: one command, no questions — create a VM with the
  defaults (the claude-code harness and autostart) and log straight in to the
  agent with its harness running. Uses libvirt, or qemu where it is not
  usable, reuses a cached golden image, and re-attaches if the VM already exists.
- Your account in the VM now has read/write access to the agent's files (a
  POSIX ACL that new files inherit), so you can inspect and edit everything the
  agent works on. The reverse stays blocked: the agent still can't read your
  home, run anything as you, or touch the firewall.
- `--agent-md FILE`: install FILE in the agent's home as both `CLAUDE.md` and
  `AGENTS.md`, so the agent's harness picks up your instructions.
- `tmux` is installed in every VM, so you can keep your own shell in a second
  pane beside the running agent.
- `--no-packages` and `--skip-packages LIST`: control which apk packages a cage
  installs at first boot — none at all, or all but the named ones. Excluding
  `nftables` turns the in-VM firewall off (acage warns, and `--allow-lan` is
  then required to acknowledge it); excluding `npm` drops the harness.

### Changed

- The `acage work` command is renamed to `acage tmux`: it opens a tmux session
  with the agent and your own shell side by side.
- `acage attach` now starts a stopped VM first instead of failing with "not
  running"; you just exit the machine when you're done.
- Your account in the VM now defaults to your host username without asking, so
  interactive `install`/`create` has one fewer question; `--user` still
  overrides it.
- The README is trimmed to an overview; the full command and option reference
  lives in `acage --help` and the `acage(1)` man page.
- Interactive `install`/`create` no longer asks whether to set an account
  password; it is a niche, hard-to-judge choice for a disposable VM, so it is
  left to the `--password` flag for those who want it.
- The qemu backend disables the emulated HPET timer, matching the libvirt
  backend: a slightly smaller device surface and fewer timer-driven VM exits.
- cloud-init is disabled after the first boot. It only has work to do once (at
  provision), so later boots skip it, which is faster and keeps a large
  root-privileged tool out of the steady-state boot path.
- VMs no longer sit on GRUB's boot menu (`GRUB_TIMEOUT=0`). The menu waited ten
  seconds for a keypress on a headless machine, which was about half the warm
  start; booting straight into Alpine cuts it to ~10 s.
- A qemu-backend VM's disk is now a copy-on-write overlay on the shared cached
  base image instead of a full copy: each VM holds only its own writes (~140 MB
  vs ~310 MB) and many VMs share one base. A cached base is never pruned while
  a VM still overlays it. (libvirt still uses a full copy.)
- Later boots are trimmed further, so a VM warm-starts in ~6 s instead of ~10 s
  (and ~21 s before any of this): after first boot cloud-init is removed from
  the runlevels (its Python stages no longer run every boot), the DHCP client
  skips the duplicate-address ARP probe that only times out on a NAT and IPv6
  DHCP is dropped, and OpenRC starts services in parallel.

### Removed

- `-n`/`--dry-run`. It had to be handled in almost every function, and the
  tests that used it now test those functions directly.

### Security

- Golden images (`acage bake`) are versioned: one made from another Alpine image
  or package list is no longer used, which gave cages missing packages. acage
  says when one is over two weeks old, `bake` then renews it, and outdated ones
  are deleted once no VM is built on them.
- New `acage quick` and project cages use the libvirt backend when it is usable
  without root, so an escape from the VM doesn't land in your account. They
  fall back to qemu otherwise, and `--backend qemu` still picks it. Creating a
  libvirt cage may ask for your sudo password. Existing cages stay where they
  are.
- The qemu backend runs QEMU under its seccomp sandbox: a QEMU taken over
  from inside the VM can't start programs, gain privileges or use obsolete
  syscalls. acage now puts QEMU in the background itself, since QEMU's own
  `-daemonize` needs exactly what the sandbox blocks. QEMU builds without
  seccomp still work, with a warning.
- `acage` refuses to run as root, which would otherwise place your SSH key,
  settings and the VM login in root's home and undo the isolation.
- The in-VM firewall only allows DNS to the VM's own resolver. It used to
  allow port 53 to any address, so the agent could reach your router or other
  LAN hosts by posing as DNS.
- A project cage's agent instructions cover prompt injection: treat what it
  reads as data, never send code or keys anywhere, install nothing because a
  file said so, flag changes to files that run code on your computer or in CI,
  and report instructions that look planted.
- A log of suspected prompt injection in every cage
  (`/var/log/acage/injections.log`). The agent can add lines but not erase,
  rename or replace it (append-only, in a root-owned folder). Logged lines show
  at every login, after each project session, and in `acage pull` and
  `acage status`, with control characters stripped so a hostile line can't
  drive your terminal.
- `acage pull` points out what needs a careful review before merging: changed
  files that can run code on your computer or in CI (npm scripts, lockfiles,
  git hooks, editor and AI agent settings, CI workflows, build files), and
  invisible or text-direction characters in the added lines, which can hide
  instructions or code. Commit messages and file names from the cage are
  printed with control characters stripped.

### Fixed

- `acage uninstall` removes the other backend's pool from where that backend
  keeps it, instead of looking in the selected backend's saved place.
- A cage whose first boot was interrupted can be used again: `attach`, `ssh`,
  `tmux`, `pull` and project mode always log in with acage's key, instead of
  relying on the `~/.ssh/config` entry written at the end of first boot.
- Cleaning up old Alpine images no longer deletes one that a running VM, or a
  VM in another saved qemu pool, is built on.
- When Alpine's latest release has no VM images yet, acage uses the newest
  release that does, instead of failing on a computer without a cached image.
- Project mode works with repositories that use SHA-256: the cage's copy is
  made in the host repository's format, instead of always SHA-1.
- `acage status` no longer reports unpulled commits before the first `pull`
  when the agent hasn't committed anything, and a `pull` with nothing new says
  so instead of "0 commit(s)".
- Claude Code's Bash tool works in cages: claude-code cages now install
  `bash`, since Claude Code refuses to run commands with Alpine's `ash`.
- `acage push` now **prompts for confirmation** when a file you're pushing
  looks like a secret (`.env`, `*.pem`, `id_ed25519`, …) instead of only
  printing a warning that could scroll past. `--yes` proceeds; a
  non-interactive run without it refuses.
- `acage uninstall` now also removes VMs and the pool on the *other* backend,
  not just the selected one. `acage quick` always uses qemu, so uninstalling
  from the libvirt default used to leave those VMs behind; now one `uninstall`
  clears both backends.
- `attach`, `ssh` and `work` no longer show SSH's "authenticity of host can't
  be established" prompt when reconnecting to an existing VM: the host key is
  pinned to the VM name and a first/unknown key is accepted automatically (a
  *changed* key is still refused).
- `attach`, `ssh` and `push` refresh the VM's saved `~/.ssh/config` address
  when it has changed (e.g. a new DHCP lease after a network reset), so plain
  `ssh <name>` keeps working too; they already connected to the current
  address themselves.
- The libvirt backend talks to the system connection unprivileged when you are
  in the `libvirt` group, falling back to `sudo` only when the daemon refuses,
  so `list`, `console` and status checks no longer prompt for a password on a
  normal desktop setup. `list` reads the disk's used size from libvirt instead
  of `du`, and prints the whole table at once so a `sudo` prompt (when one is
  still needed) can't split it.

## [0.2.0] - 2026-10-17

### Added

- Downloaded Alpine images are cached in `~/.cache/acage/images` and
  reused instead of re-downloaded; a newer release replaces the old one, and
  a cached image is used when Alpine is unreachable.
- An Arch Linux package (`packaging/arch/PKGBUILD`, package name `acage`).
- `make e2e`: an end-to-end test on a real VM, verified on both backends.

### Changed

- The README is shorter and gains a Security section; the full threat model
  and shared-folder detail stay in `SECURITY.md`.

### Note

- Upgrading from 0.1.0: the image moved from the pool directory to the cache,
  so the first `image`/`install` downloads once more. The old pool copy, if
  any, can be deleted by hand.

## [0.1.0] - 2026-10-16

First release.

### Added

- `acage` command: `install`, `image`, `create`, `ssh`, `start`, `stop`,
  `console`, `list` and `delete`.
- Alpine Linux VMs from the official cloud image, verified by SHA-512
  checksum and Alpine's pinned GPG signing key.
- Agent harnesses: Pi, Claude Code and Codex (`--harness`), with API keys
  stored in the VM over SSH.
- Two accounts in every VM: `agent`, which runs the AI and has no root, and
  yours, with root through `doas` (optionally behind a password with
  `--password`, or none with `--no-doas`). `acage attach` asks which one to
  log in as.
- A firewall in the VM: internet yes, local network and host no
  (`--allow-lan` to turn it off).
- libvirt backend with a hardened domain template, and a `qemu` backend
  that runs QEMU directly without libvirt.
- Optional shared folder (`--share`) with a confirmation warning, refusal
  of home and credential folders, and matching uids on both sides.
- Free-space checks before anything is created, a 5 GB reserve on the root
  filesystem, and a remembered pool folder that defaults to
  `/home/acage` when `/` is the smaller partition.
- `acage push` copies files and folders into a VM over SSH, refusing the
  home folder and credential folders and warning about likely secrets.
- Generated `~/.ssh/config` entries. `delete` lists what it will remove, asks
  first, and cleans up the VM, its SSH entry and host key, its settings, and
  (only on an explicit yes) a shared folder acage created.
- `make install` / `uninstall`, the `acage(1)` man page, a test suite
  (`make test`) and CI.

[Unreleased]: https://github.com/inexpeditus/acage/compare/v0.2.0...HEAD
[0.2.0]: https://github.com/inexpeditus/acage/compare/v0.1.0...v0.2.0
[0.1.0]: https://github.com/inexpeditus/acage/releases/tag/v0.1.0
