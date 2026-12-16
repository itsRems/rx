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

Ask the person only for:
- a `railway login` (they type it; it opens a browser),
- which Railway workspace to use,
- the folder their code lives in (default `~/Dev`).

Never print, copy or store a secret. The boxes must never hold a GitHub token,
a Railway token or any other credential: code only moves over SSH from the laptop.

### 1. Install rx

```sh
curl -fsSL https://raw.githubusercontent.com/itsRems/rx/main/install.sh | bash
```

This needs `git`, `ssh`, `node` (20 or newer), `python3`, and bash 4 or newer first on PATH. macOS ships bash 3.2, so run `brew install bash` there first. Check that `rx` is on PATH; it installs to `~/.local/bin`.

### 2. Make the box

Check `railway whoami`. If it fails, ask the person to run `railway login`.

Use a workspace on a plan that allows 24 vCPU / 24 GB services (Railway Pro). If the person's company has an rx pack (a setup page for their repos), it says which workspace to use; follow it.

```sh
mkdir -p ~/.config/rx/railway && cd ~/.config/rx/railway
railway init --name rx --workspace "<workspace name or id>"
railway add --service box-1 --repo itsRems/rx --branch box \
  --variables RAILWAY_DOCKERFILE_PATH=box/Dockerfile
railway service link box-1
railway volume add --mount-path "<their code folder, absolute, e.g. /Users/sam/Dev>"
```

- **Branch:** the `box` branch only moves when the box image changes, so new rx releases never restart your box mid-run.
- **Mount path:** use the same absolute path as on the laptop. Boxes mirror each checkout at the path it has locally, and the volume keeps dependency caches warm across redeploys.
- **Region:** `railway scale --service box-1 <nearest region>=1` adds a region and keeps the default. Set the default region to `=0` in the same command if it differs.
- **Sizing:** leave it alone. On Pro a service can use up to 24 vCPU and 24 GB.
- **If the repo deploy fails:** for example, Railway can't reach GitHub for this workspace. Deploy from the local install instead: `cd ~/.local/share/rx && railway up --service box-1 --detach`. If your harness refuses `railway up`, ask the person to run that exact line.

Wait until `railway service status --service box-1` says the deploy succeeded.

### 3. Connect over SSH

Use a dedicated key. A key can be registered with only one Railway account, so an existing personal key may already belong to someone else's account.

```sh
[ -f ~/.ssh/id_ed25519_rx ] || ssh-keygen -t ed25519 -f ~/.ssh/id_ed25519_rx -N "" -C rx
railway ssh keys add --key ~/.ssh/id_ed25519_rx.pub --name rx
railway ssh config --service box-1 --path ~/.config/rx/ssh_config \
  -i ~/.ssh/id_ed25519_rx --alias rx-box-1
```

If 2FA blocks `keys add`, ask the person to run it themselves.

### 4. Configure rx

Edit `~/.config/rx/config`:

```sh
RX_BOXES="rx-box-1"
RX_ROOTS="<their code folder, e.g. /Users/sam/Dev>"
```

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

### 7. Repo extras (optional)

- A repo can ship a profile, `.rx/profile.sh`, that sets how heavy commands are and the env tests need; see `examples/repo-profile.sh`. If it lives at another path, write `RX_PROFILE=<path>` into `~/.config/rx/repos/<repo>.sh`.
- Dev stacks and browser QA on boxes (`rx --stack`, `rx --attach`) need a repo profile that knows how to start the stack. Follow the repo's own rx page if it has one.
- More boxes: repeat steps 2–3 with `box-2`/`rx-box-2` and add them to `RX_BOXES`. Each checkout sticks to one box, and the pool spreads checkouts across them.

Tell the person what you set up, what `rx doctor` printed, and the agent line you added.
