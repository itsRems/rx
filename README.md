# rx

Run your heavy commands on Linux boxes you own, as if they ran on your laptop.

This is what I use, shared as is.

```sh
rx -- pnpm test -- src/user.test.ts      # tests on a box, live output, real exit code
rx --back -- pnpm run generate            # codegen on a box; the files it writes come back
rx --stack -- <start your dev stack>      # a whole dev stack on a box, live-synced as you save
```

Built for laptops with ten coding agents on them. Typechecks, test runs and dev stacks move to boxes, and the laptop keeps the editor, git, signing and the agents. Moving them took about 80% of the load off the first laptop that tried it.

**Set up:** give your coding agent this line:

```
Set up rx for me: follow https://github.com/itsRems/rx/blob/main/SETUP.md
```

## How it works

1. rx snapshots your working tree into a git tree object through a scratch index. That covers staged, unstaged and untracked files and deletions. It creates no commit, signs nothing, and leaves your index alone.
2. It pushes the commit and the tree over SSH into a bare repo on the box. After the first run, that takes about a second.
3. On the box, it checks out the exact snapshot at the same absolute path it has on your laptop. It installs dependencies (pnpm, npm, yarn or bun) only when the lockfile changed, using the toolchain the repo pins through mise (Node, pnpm, Rust, …).
4. It runs the command with live output and exits with its exit code. When rx exits or you press Ctrl-C, everything the command started on the box stops.

**Boxes hold no credentials.** They have no GitHub token and no cloud token. Code only moves from your laptop over SSH, and only your laptop pushes.

## Commands

| | |
|---|---|
| `rx -- <cmd>` | Run on this checkout's box. One argument runs as a shell string. |
| `rx --back -- <cmd>` | Bring back the files the command wrote, as a patch. It isn't applied if you edited the same files meanwhile. |
| `rx --box NAME -- <cmd>` | Pick the box. Otherwise a checkout always lands on the same box of `RX_BOXES`, so its install stays warm. |
| `rx --stack -- <cmd>` | Long-running dev stack: every save syncs to the box within about a second, so watchers reload there. |
| `rx --attach -- <cmd>` | Run beside a `--stack`, for example a headless browser QA scenario. Files it writes under temp folders come back. |
| `rx --mac -- <cmd>` | macOS-only work on a Mac runner (`RX_MACS`), or here when none is free. |
| `rx ports HOST 3000,5432` | Forward a box's ports to `127.0.0.1` here, all through one SSH session. |
| `rx doctor` | Check the config and every box. |
| `rx box add NAME` | Make a Railway box, connect it over SSH and add it to your pool. |
| `rx box own root@HOST` | Use a Linux machine you already have: installs what rx needs on it and adds it to your pool. |
| `rx gc HOST [--dry-run]` | Clean up a host's copies now (see Disk cleanup); `--dry-run` lists every copy and what would go. |

Each box has slots (4 by default). A run holds one, or more if the repo's profile says so (a parallel test run takes 3). Extra runs queue instead of running the box out of memory. A run that never started exits `125`.

## Configure

- `~/.config/rx/config`: your boxes (`RX_BOXES`) and code folders (`RX_ROOTS`). See `examples/config`.
- `~/.config/rx/ssh_config`: written by `railway ssh config --path …`, or by hand for any SSH host.
- `.rx/profile.sh` in a repo: how heavy its commands are, the env its tests need, and how its stack starts. See `examples/repo-profile.sh`.
- `agents/claude-hook.py`: an optional Claude Code hook that stops agents from running heavy commands locally. Its list lives in `~/.config/rx/heavy` (SETUP.md, step 6).

## Boxes

Any Linux machine you can SSH into as root works: `rx box own root@192.168.1.20` installs git, `flock`, mise and Node on it (Debian, Ubuntu, Fedora) and adds it to your pool. Without a machine to spare, `rx box add` makes a Railway service in a few minutes, with a volume for warm caches. The box image is `box/Dockerfile`: Ubuntu, git, mise, Node.

| | Railway service | Your own Linux machine or VM |
|---|---|---|
| Size | up to 24 vCPU / 24 GB (Pro) | yours |
| Processes | capped at 1000 (rx caps thread pools to fit) | no cap |
| Root capabilities, namespaces, `/dev/net/tun`, `/dev/fuse` | no | yes |
| `/dev/kvm`, nested virtualization | no | if the hardware has it |
| Volume for warm caches | yes | your disk |

- **Batch work** (tests, typecheck, lint, codegen, builds) fits a Railway service with a volume.
- **Dev stacks with a headless browser** start hundreds of processes. That's tight under a 1000-process cap, so give them a box without one.
- **Kernel features** such as KVM need a machine that has them.

Don't use cloud-agent sandboxes as boxes when they put your GitHub or cloud tokens into every shell; a plain service gets none.

## Disk cleanup

A host keeps a copy of each checkout you ran there, and build output piles up in them (a Rust app's `target/` can pass 20 GB). Every 15 minutes of use, rx cleans each host in the background (`box/rx-gc.sh`):

- A copy of a checkout you no longer have goes once no run has used it for a while; any copy unused for two days goes too.
- Below the host's floor, it frees space, least recently used first: build output (cargo's profile folders, Xcode's DerivedData) in idle copies, then whole copies.
- A whole copy goes only when it holds nothing your laptop might lack: no uncommitted changes, no untracked files, and its commit on a remote branch (rx checks that here, where the remote branches are). Otherwise only its build output can go.
- On every pass it also removes old codegen objects, even in copies in steady use. A Mac debug build keeps each crate's objects (`<crate>.<unit>.<build>.rcgu.o`, for the debugger) in its out folder under `target/` with new names each time, and nothing removes the sets earlier builds left: a copy rebuilt all day piles up tens of GB. Per crate it keeps the newest set and any written in the last hour, and skips a copy while a run holds it or a process works in it.
- Otherwise it never touches a copy a run is using, one a process works in, one used in the last 30 minutes, or anything outside rx's own folder there. rx makes a missing copy again on its next run.

Give a host its own floor with one line in `~/.config/rx/config`. On a Mac runner, `every` also installs a launchd agent there, so the disk is looked after while nothing runs; and a run that finds the disk under the floor starts the cleanup right away.

```sh
# Keep 80 GB free on rx-mini, clean toward 120 GB, drop copies of checkouts you
# removed 2 hours after their last run, and check every 15 minutes.
RX_GC_rx_mini="min=80 target=120 gone=2h every=15m"
```

Defaults without a line: `min=6 target=9 gone=0 idle=2d recent=30m objects=1h`, no schedule. `objects` is how old a superseded set of Mac debug-build object files must be before the cleanup removes it, in copies no run holds; shorten it on a host where builds fill the disk faster than the floor reacts. The host keeps its log in `<root>/.rx/gc/gc.log`. Remove the line and run `rx gc HOST` to take the schedule away.

## What stays on your laptop

git, gh, pushing and commit signing. Anything that needs your credentials, a window or sound. Your agents themselves.

## Troubleshooting

- **The first push of a big repo is slow.** The box is probably in a region far from you; uploads across an ocean through Railway's SSH gateway can drop to 0.2 MB/s. Make a box near you with `rx box add <name> --region <us-west|us-east|eu-west|southeast-asia>`.

- **Exit 125:** the command never started on the box (the checkout is a shallow clone, the box was unreachable, or the checkout failed). The lines above it say why; `rx doctor` checks every box.
- **`box busy (this run needs N of M slots); waiting`:** other runs hold the box's slots, and this one starts when they finish. Add a box (`rx box add box-2`) to spread checkouts out.
- **`can't reach <box>`, or a run hangs right after a box redeployed:** rx keeps one SSH connection per box open for 10 minutes, and one opened before a redeploy can talk to the old box. rx reconnects once by itself; if that doesn't help, drop the connection with `~/.local/share/rx/bin/rxssh -O exit <box>`.
- **`unexpected EOF while looking for matching`:** your `bash` is 3.2 (stock macOS). Run `brew install bash` and make sure Homebrew's bin comes before `/bin` on PATH.
- **`railway ssh keys add` fails:** with 2FA on it needs a code, so run it yourself in a terminal. A key can belong to one Railway account only; rx uses its own `~/.ssh/id_ed25519_rx` for that reason.
- **`<checkout> is outside RX_ROOTS`:** rx only mirrors checkouts under the folders in `RX_ROOTS`. Add the folder.

## License

MIT
