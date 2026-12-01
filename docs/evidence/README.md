# Evidence

Screenshots and terminal captures that back the claims in the task reports. Every image here is
generated from a **real captured run** — nothing is re-typed or staged by hand. The capture command
is shown inside the image and repeated in the table below, so any image can be reproduced.

## Rules

1. **Capture first, render second.** Run the command on the real VM, save stdout/stderr to a text
   file, then render that file with `scripts/render-evidence.py`. Never edit the text before
   rendering.
2. **Name by task and order:** `docs/evidence/<TASK>/NN-short-description.png`.
3. **Reference every image from the task report** (`reports/<TASK>-*.md`) so the evidence sits next
   to the claim it supports.
4. **No secrets.** Never capture a command that prints a password, token, key or `.env` content.
5. **Web UI** uses headless Firefox:
   `firefox --headless --screenshot out.png --window-size 1440,900 <url>`.

## B06 — storage capacity report

| Image | VM | Capture command |
|---|---|---|
| `B06/01-report-nc.png` | nc-server | `lab-storage-report` |
| `B06/02-report-storage.png` | storage-server | `/tmp/06-storage-report.sh` (repo copy) |
| `B06/03-json.png` | nc-server | `lab-storage-report --json \| jq .` |
| `B06/04-threshold-test.png` | nc-server | `bash 06-threshold-test.sh /usr/local/sbin/lab-storage-report` |
| `B06/05-reasons.png` | nc-server | `lab-storage-report --inode-warn 5` |

Reproduce one image:

```bash
cd ~/Desktop/projects/sysadmin-lab
./scripts/lab.sh ssh nc 'lab-storage-report; echo "exit=$?"' > /tmp/b06-nc.txt
python3 scripts/render-evidence.py \
  --title 'nc-server — B06 storage report' \
  --command 'lab-storage-report' \
  --input /tmp/b06-nc.txt \
  --output docs/evidence/B06/01-report-nc.png
```

`render-evidence.py` only draws the text it is given plus the command label; it does not format or
rewrite the output. It colours status tokens (`OK`/`WARN`/`CRIT`, `PASS`/`FAIL`, JSON `status`)
so the image is readable, but the characters are the captured ones.
