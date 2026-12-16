# .rx/profile.sh: a repository's settings for rx boxes. rx sources it on the
# box (bash, cwd = the checkout) after checking out your snapshot. Both hooks
# are optional. A repo that keeps it elsewhere: put RX_PROFILE=<path> in
# ~/.config/rx/repos/<repo>.sh.
#
# Available: RX_MODE (run|stack|attach), RX_BACK, RX_BOX, RX_BOX_INDEX,
# RX_STATE (the box's rx folder), RX_OS, RX_CMD, RX_KEY (this checkout's id),
# and rx_daemon <logfile> <command...> for helpers that outlive the run.

# How many of the box's slots a command needs (default 1).
rx_slots() {
  case "$1" in
    *"test"*) echo 3 ;;  # a parallel test run uses most of the box's memory
    *) echo 1 ;;
  esac
}

# Runs right before the command, after the dependency install; exports reach it.
rx_before() {
  [ "$RX_MODE" = run ] || return 0
  export TEST_MAX_WORKERS=4
}
