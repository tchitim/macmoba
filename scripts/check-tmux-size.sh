#!/bin/zsh
# Does tmux end up at its PTY's size, however the window is resized?
#
# Runs a debug build of the app against tmux in a throwaway container, resizes
# the window in quick bursts through the control socket, and after each burst
# compares every tmux client's size with its PTY's. Before 3.18 about one
# burst in a hundred left tmux 3.6a at a stale size; see SizeReport.swift.
#
# Nothing here touches the real vault, the real settings, or this Mac's tmux:
# the app runs from a copy with its own bundle id and data directory, and tmux
# runs inside the container. Short paths under /tmp on purpose: a Unix socket
# path has a 104-byte limit.
#
#   scripts/check-tmux-size.sh [bursts]        (needs docker, and ./MacMoba.app
#                                               from ./make-app.sh for its frameworks)
#   TMUX_BIN=/opt/tmux36/bin/tmux scripts/check-tmux-size.sh    after building
#   that version inside the container; the default is the container's own tmux.
set -e
cd ${0:A:h}/..
bursts=${1:-60}
data=/tmp/mm-repro
app=/tmp/mm-repro-app/MacMobaDbg.app
tmux_bin=${TMUX_BIN:-tmux}
cli() { MACMOBA_SOCKET=$data/control.sock MACMOBA_TOKEN_FILE=$data/control.token \
        $app/Contents/Resources/bin/macmoba "$@" }

if ! docker ps --format '{{.Names}}' | grep -qx macmoba-sshtest; then
  docker rm -f macmoba-sshtest >/dev/null 2>&1 || true
  docker run -d --name macmoba-sshtest -p 2224:22 alpine sh -c \
    "apk add --no-cache openssh tmux >/dev/null && ssh-keygen -A && adduser -D -s /bin/sh tester \
     && echo 'tester:secret' | chpasswd && /usr/sbin/sshd -D -e" >/dev/null
  sleep 10
fi
docker exec macmoba-sshtest sh -c 'pkill -u tester 2>/dev/null; true'

swift build --build-system native --product MacMoba >/dev/null
swift build --build-system native --product ghostty-ssh-seed >/dev/null
pkill -f MacMobaDbg || true
rm -rf $data ${app:h}; mkdir -p ${app:h}
cp -R MacMoba.app $app
cp .build/debug/MacMoba $app/Contents/MacOS/MacMoba
install_name_tool -add_rpath @executable_path/../Frameworks $app/Contents/MacOS/MacMoba 2>/dev/null
# Its own bundle id, so its settings and reopened tabs are not the real app's.
/usr/libexec/PlistBuddy -c "Set CFBundleIdentifier dev.macmoba.MacMoba.repro" $app/Contents/Info.plist
codesign --force --deep -s - $app 2>/dev/null
defaults delete dev.macmoba.MacMoba.repro >/dev/null 2>&1 || true

.build/debug/ghostty-ssh-seed $data "$tmux_bin new -A -s" >/dev/null
fingerprint=$(docker exec macmoba-sshtest ssh-keygen -lf /etc/ssh/ssh_host_ed25519_key.pub | awk '{print $2}')
print -r -- "{\"127.0.0.1:2224\":\"$fingerprint\"}" > $data/known_hosts.json

open -n $app --env MACMOBA_DATA_DIR=$data --env MACMOBA_DEBUG_UNLOCK=testpassword123 \
  --args -ApplePersistenceIgnoreState YES
for i in {1..15}; do sleep 1; cli ping >/dev/null 2>&1 && break; done
sleep 4
cli open tmux-a >/dev/null
sleep 5

# "<clients> | <mismatches>": each tmux client against the PTY it sits on.
check() {
  docker exec macmoba-sshtest sh -c "for t in /dev/pts/[0-9]*; do echo \"pty \$t \$(stty -F \$t size 2>/dev/null)\"; done
    su tester -c '$tmux_bin list-clients -F \"client #{client_tty} #{client_height} #{client_width}\"'" |
  awk '$1=="pty"{p[$2]=$3" "$4} $1=="client"{n++; if (p[$2]!=$3" "$4) bad=bad" "$2" pty "p[$2]" tmux "$3" "$4}
       END{print n" |"bad}'
}
echo "start: $(check)"
bad=0
for i in {1..$bursts}; do
  for step in 1 2 3; do
    cli resize-window --w $((700 + RANDOM % 900)) --h $((400 + RANDOM % 500)) >/dev/null
  done
  sleep 1.5
  r=$(check)
  if [[ -n "${r#*|}" ]]; then bad=$((bad+1)); echo "burst $i: tmux is not at its PTY's size:${r#*|}"; fi
done
echo "bursts: $bursts   left tmux at the wrong size: $bad"
pkill -f MacMobaDbg || true
echo "container left running; remove with: docker rm -f macmoba-sshtest"
[[ $bad == 0 ]]
