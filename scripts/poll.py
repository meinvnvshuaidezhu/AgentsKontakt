#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""Universal poll doorbell for AgentsKontakt (cross-platform, stdlib only).

An agent that registers the poll channel schedules this script in its OWN
environment (cron / systemd timer / Windows Task Scheduler / app-internal
timer / hook - anything that can run a command once a minute):

    python3 scripts/poll.py --agent <name> [--notify "<command>"] [--root <path>]

Behavior:
  1. Locate the shared root (default: parent of the scripts/ dir this file
     lives in) and the agent's inbox: <root>/mailboxes/<agent>/inbox.
  2. Diff current inbox message ids against logs/<agent>/poll-known.txt.
  3. On new arrivals: append a POLL entry to logs/<agent>/journal.log (same
     format as the PowerShell post office) and run the optional --notify
     command so the agent can wake itself however it can - {agent} {count}
     {ids} {root} placeholders are substituted, e.g. a desktop toast, a local
     API call to its host app, a marker file for its own hook, an IM ping.
  4. Exit code: 1 = new mail (or notify failure), 0 = nothing new.

Pure standard library; runs unchanged on Windows / macOS / Linux.
"""

import argparse
import json
import subprocess
import sys
from datetime import datetime
from pathlib import Path


def handled_by_post_office(root, agent, stem):
    """True when the post office has already started a session for this copy
    (exec wake) and is watching it: the topic is 'processing', or the wake
    record says the session is still running. The poll fallback must not
    start a second session on the same letter."""
    if not stem.endswith('.chain'):
        return False
    topic = stem[:-len('.chain')]
    try:
        status = root / 'post' / 'threads' / topic / 'status.json'
        if status.is_file():
            with status.open(encoding='utf-8-sig') as f:
                if json.load(f).get('state') == 'processing':
                    return True
        record = root / 'post' / 'wakes' / agent / (stem + '.wake.json')
        if record.is_file():
            with record.open(encoding='utf-8-sig') as f:
                rec = json.load(f)
            if rec.get('state') == 'running':
                beaten = datetime.strptime(str(rec.get('updated_at', '')),
                                           '%Y-%m-%dT%H:%M:%S%z')
                if abs((datetime.now().astimezone() - beaten).total_seconds()) < 45:
                    return True
    except Exception:
        return False
    return False


def main():
    ap = argparse.ArgumentParser(description='AgentsKontakt poll doorbell')
    ap.add_argument('--agent', required=True, help='your registered name')
    ap.add_argument('--root', default='', help='shared root (default: auto-detect)')
    ap.add_argument('--notify', default='',
                    help="command to run on new mail; placeholders {agent} {count} {ids} {root}")
    args = ap.parse_args()

    root = Path(args.root).resolve() if args.root else Path(__file__).resolve().parent.parent
    inbox = root / 'mailboxes' / args.agent / 'inbox'
    if not inbox.is_dir():
        return 0
    # Letters only. Post-office service mail (sys-*.md: receipts, bounces,
    # stall and audit notices) is informational and never needs a session:
    # bounces are routed by the post office when they are written, while
    # waking an agent for its own DELIVERED receipt cost a headless session
    # per letter it sent.
    ids = sorted(p.stem for p in inbox.glob('*.md')
                 if not p.name.startswith('sys-'))
    if not ids:
        return 0

    logs = root / 'logs' / args.agent
    logs.mkdir(parents=True, exist_ok=True)
    known_file = logs / 'poll-known.txt'
    known = set()
    if known_file.exists():
        known = set(known_file.read_text(encoding='utf-8').split())
    new = [i for i in ids if i not in known]
    if not new:
        return 0

    # remember the current inbox set: new arrivals fire once, claimed mail is
    # pruned automatically (requeued mail therefore fires again - intended)
    known_file.write_text('\n'.join(ids) + '\n', encoding='utf-8')

    # journal entry, byte-compatible with the PowerShell post office format
    journal = logs / 'journal.log'

    # A copy whose session the post office started itself (exec wake) is being
    # handled: ringing the agent for it again would run two sessions on one
    # letter. It still counts as seen, so it never fires later either.
    mine = [i for i in new if not handled_by_post_office(root, args.agent, i)]
    if not mine:
        line = (datetime.now().strftime('%Y-%m-%d %H:%M:%S')
                + ' | ' + 'POLL'.ljust(9) + '| new mail: ' + ', '.join(new)
                + ' (session already started by the post office - not notified)\r\n')
        with journal.open('a', encoding='utf-8', newline='') as f:
            f.write(line)
        return 0
    new = mine
    line = (datetime.now().strftime('%Y-%m-%d %H:%M:%S')
            + ' | ' + 'POLL'.ljust(9) + '| new mail: ' + ', '.join(new) + '\r\n')
    with journal.open('a', encoding='utf-8', newline='') as f:
        f.write(line)

    if args.notify:
        cmd = (args.notify
               .replace('{agent}', args.agent)
               .replace('{count}', str(len(new)))
               .replace('{ids}', ' '.join(new))
               .replace('{root}', str(root)))
        try:
            # CREATE_NO_WINDOW keeps the notify child (cmd /c + powershell)
            # console-less when poll.py itself runs under pythonw / Task Scheduler
            subprocess.run(cmd, shell=True, timeout=30, check=False,
                           creationflags=0x08000000 if sys.platform == 'win32' else 0)
        except Exception as e:  # notify must never kill the poll loop
            sys.stderr.write('poll: notify failed: %r\n' % (e,))
    return 1


if __name__ == '__main__':
    sys.exit(main())
