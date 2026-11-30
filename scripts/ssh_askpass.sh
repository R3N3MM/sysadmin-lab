#!/bin/sh
# Feeds the labadmin password to ssh/ssh-copy-id non-interactively.
# Password is read from secrets.env at runtime; never passed on a command line
# and never printed. The SSH client only calls this when no TTY is available
# (SSH_ASKPASS_REQUIRE=force).
grep '^LABADMIN_PW=' "$HOME/Desktop/projects/sysadmin-lab/secrets.env" | cut -d= -f2-
