# Set up rx

Give this line to your coding agent:

```
Set up rx for me: follow https://github.com/itsRems/rx/blob/main/SETUP.md
```

---

## For the agent

You are setting up rx for the person you work with. With rx, their heavy commands
(tests, typechecks, lint, builds, dev stacks) run on Linux boxes they own,
not on their laptop. Follow these steps in order and check each one before
moving on.

Ask the person first: do they have a Linux machine they can SSH into as root, or should a Railway service be the box? Then ask only for:
- their own machine: its address,
- Railway: a `railway login` (they type it; it opens a browser) and which workspace to use,
- the folder their code lives in (default `~/Dev`).

Never print, copy or store a secret. The boxes must never hold a GitHub token,
a Railway token or any other credential: code only moves over SSH from the laptop.

### 1. Install rx

```sh
curl -fsSL https://raw.githubusercontent.com/itsRems/rx/main/install.sh | bash
```

This needs `git`, `ssh`, `node` (20 or newer), `python3`, and bash 4 or newer first on PATH. macOS ships bash 3.2, so run `brew install bash` there first. Check that `rx` is on PATH; it installs to `~/.local/bin`.

### 2. Make a Railway project

Skip this with their own machine.

Check `railway whoami`. If it fails, ask the person to run `railway login`.

Use a workspace on a plan that allows 24 vCPU / 24 GB services (Railway Pro). If the person's company has an rx pack (a setup page for their repos), it says which workspace to use; follow it.

```sh
mkdir -p ~/.config/rx/railway && cd ~/.config/rx/railway
railway init --name rx --workspace "<workspace name or id>"
```

### 3. Set rx's code folder

In `~/.config/rx/config`, set `RX_ROOTS` to the person's code folder, as an absolute path:

```sh
RX_ROOTS="/Users/sam/Dev"
```

Boxes mirror each checkout at the path it has on the laptop. A box's volume goes at that same path, so dependency caches survive redeploys.

### 4. Add a box

**Their own Linux machine:**

```sh
rx box own root@<address>
```

It makes `~/.ssh/id_ed25519_rx` if it's missing, lets that key in through the person's own SSH setup, installs git, `flock`, mise and Node there (Debian, Ubuntu, Fedora), and adds the machine to `RX_BOXES`. If it can't log in, it prints the line to add on that machine. Go on to step 5.

**A Railway service:**

```sh
rx box add box-1
```

This one command:
1. makes `~/.ssh/id_ed25519_rx` if it's missing and registers it with Railway, once;
2. creates the service `box-1` from rx's image, with a volume at the first `RX_ROOTS` folder;
3. waits for the deploy: the first build takes 4 to 12 minutes, depending on how busy Railway's builders are;
4. writes the SSH config for `rx-box-1` into `~/.config/rx/ssh_config`;
5. adds `rx-box-1` to `RX_BOXES`.

It prints every `railway` command before it runs it. Running it again for an existing box only reconnects that box.

- The box goes to the Railway region nearest this machine's time zone (`us-west`, `us-east`, `eu-west` or `southeast-asia`); `--region <region>` overrides it. Distance matters: a box across an ocean took uploads at 0.2 MB/s where a near one took 38 MB/s, so a big repo's first push went from about 30 s to an hour.
- More boxes: `rx box add box-2`. Each checkout sticks to one box, and the pool spreads checkouts across them.
- A box only for dev stacks: `rx box add qa-1 --no-pool` keeps batch work off it. `rx box -h` lists every option.
- If 2FA blocks `railway ssh keys add`, ask the person to run the printed line, then run `rx box add` again.

<details>
<summary>The same by hand, or when the repo deploy fails</summary>

```sh
cd ~/.config/rx/railway
[ -f ~/.ssh/id_ed25519_rx ] || ssh-keygen -t ed25519 -f ~/.ssh/id_ed25519_rx -N "" -C rx
railway ssh keys add --key ~/.ssh/id_ed25519_rx.pub --name rx
railway add --service box-1 --repo itsRems/rx --branch box \
  --variables RAILWAY_DOCKERFILE_PATH=box/Dockerfile
railway service link box-1
railway volume add --mount-path "/Users/sam/Dev"
railway service status --service box-1     # repeat until it says SUCCESS
railway ssh config --service box-1 --path ~/.config/rx/ssh_config \
  -i ~/.ssh/id_ed25519_rx --alias rx-box-1
```

Then set `RX_BOXES="rx-box-1"` in `~/.config/rx/config`.

If Railway can't deploy from GitHub for this workspace, deploy from the local install instead: `cd ~/.local/share/rx && railway up --service box-1 --detach`. If your harness refuses `railway up`, ask the person to run that exact line.

Boxes deploy from rx's `box` branch, which only moves when the box image changes, so a new rx release never restarts a box mid-run.
</details>

### 5. Check it

```sh
rx doctor                      # every box reachable, its CPU, memory and disk
cd <any git checkout under RX_ROOTS>
rx -- uname -a                 # runs on the box
rx -- 'exit 3'; echo $?        # prints 3: exit codes come back
```

The first run of a checkout uploads its history and installs its dependencies. That takes about a minute. Later runs send only what changed, in about a second.

### 6. Teach your agents

Append this to the person's global agent instructions (`~/.claude/CLAUDE.md`, `~/.codex/AGENTS.md`, or both):

```md
## Heavy commands run on rx boxes

Prefix tests, typechecks, lint and builds with `rx --` from the checkout root,
e.g. `rx -- pnpm test -- path/to/file.test.ts`. Use `rx --back --` when the
command writes files you need here (codegen, `lint --fix`). Always pass test
files: never start a whole suite. Keep local: git, gh, pushing, commit signing,
anything that needs credentials, a browser window or a GUI. `rx doctor` checks
the boxes. A run that exits 125 never started on the box; read its message.
```

**Optional, ask the person first:** a Claude Code hook that refuses heavy commands run locally and tells the agent to add `rx --`. Add this to `~/.claude/settings.json`, merging with any `hooks` already there:

```json
{
  "hooks": {
    "PreToolUse": [
      { "matcher": "Bash",
        "hooks": [{ "type": "command", "command": "python3 \"$HOME/.local/share/rx/agents/claude-hook.py\"" }] }
    ]
  }
}
```

It catches `vitest`, `pnpm test`, `tsc`, `turbo run typecheck`, `cargo build`/`test`, `go build`/`test`/`vet` and `bazel build`/`test` by default. To change the list, put one regular expression per line in `~/.config/rx/heavy`. `RX_LOCAL=1 <command>` runs one here on purpose.

### 7. Repo extras (optional)

- A repo can ship a profile, `.rx/profile.sh`, that sets how heavy commands are and the env tests need; see `examples/repo-profile.sh`. If it lives at another path, write `RX_PROFILE=<path>` into `~/.config/rx/repos/<repo>.sh`.
- Dev stacks and browser QA on boxes (`rx --stack`, `rx --attach`) need a repo profile that knows how to start the stack. Follow the repo's own rx page if it has one.

If a step fails, check [Troubleshooting](README.md#troubleshooting).

Tell the person what you set up, what `rx doctor` printed, and the agent line you added.
