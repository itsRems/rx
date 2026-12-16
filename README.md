# rx

Run your heavy commands on Linux boxes you own, as if they ran on your laptop.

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
3. On the box, it checks out the exact snapshot at the same absolute path it has on your laptop. It installs dependencies only when the lockfile changed, using the toolchain the repo pins through mise (Node, pnpm, Rust, …).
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

Each box has slots (4 by default). A run holds one, or more if the repo's profile says so (a parallel test run takes 3). Extra runs queue instead of running the box out of memory. A run that never started exits `125`.

## Configure

- `~/.config/rx/config`: your boxes (`RX_BOXES`) and code folders (`RX_ROOTS`). See `examples/config`.
- `~/.config/rx/ssh_config`: written by `railway ssh config --path …`, or by hand for any SSH host.
- `.rx/profile.sh` in a repo: how heavy its commands are, the env its tests need, and how its stack starts. See `examples/repo-profile.sh`.

## Boxes

Any Linux machine you can SSH into as root works. The setup guide uses Railway services, which take a minute to create and come with a volume for warm caches. The box image is `box/Dockerfile`: Ubuntu, git, mise, Node.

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

## What stays on your laptop

git, gh, pushing and commit signing. Anything that needs your credentials, a window or sound. Your agents themselves.

## License

MIT
