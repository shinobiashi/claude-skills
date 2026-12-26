#!/usr/bin/env bash
# Scenario tests for inventory.py against a stand-in for docker (no Docker, no network).
# Usage: bash test-inventory.sh [path/to/inventory.py]
# PYTHON=/usr/bin/python3 runs the script with another python3.
# The helper functions are called through expect.
# shellcheck disable=SC2329
set -uo pipefail

SCRIPT="${1:-$(cd "$(dirname "$0")" && pwd)/inventory.py}"
PYTHON="${PYTHON:-python3}"
W="$(mktemp -d)"
trap 'chmod -R u+rwx "$W" 2>/dev/null; rm -rf "$W"' EXIT
cd "$W" || exit 2
REAL="$(pwd -P)"
PASS=0
FAIL=0
export HOME="$W/home"
export STUB="$W/stub"
export DOCKER_CLEANUP_DOCKER="$W/stub-docker"
unset WP_ENV_HOME DOCKER_CLEANUP_KNOWN
mkdir -p "$HOME" "$STUB"

ok()  { PASS=$((PASS + 1)); echo "  ok   - $1"; }
bad() { FAIL=$((FAIL + 1)); echo "  FAIL - $1"; }
# expect NAME CMD...: CMD must succeed.
expect() {
	local name="$1"
	shift
	if "$@"; then ok "$name"; else
		bad "$name"
		printf '%s\n' "exit $RC" "$OUT" "$ERR" | LC_ALL=C sed 's/^/         | /'
	fi
}
# run ARGS...: stdout in $OUT, stderr in $ERR, the exit status in $RC.
run() {
	"$PYTHON" -B "$SCRIPT" "$@" >"$W/out" 2>"$W/err"
	RC=$?
	OUT="$(cat "$W/out")"
	ERR="$(cat "$W/err")"
}
status() { [ "$RC" -eq "$1" ]; }
out_has() { LC_ALL=C grep -qF -- "$1" <<<"$OUT"; }
out_line() { LC_ALL=C grep -qxF -- "$1" <<<"$OUT"; }
err_has() { LC_ALL=C grep -qF -- "$1" <<<"$ERR"; }
# row TIER KIND NAME [TEXT]: a row with these three cells first (and TEXT in its last cell).
row() {
	LC_ALL=C awk -F'\t' -v t="$1" -v k="$2" -v n="$3" -v w="${4-}" \
		'$1 == t && $2 == k && $3 == n && (w == "" || index($6, w)) { found = 1 } END { exit !found }' <<<"$OUT"
}
# named NAME: some row is about NAME, in any tier.
named() { LC_ALL=C awk -F'\t' -v n="$1" '$3 == n { found = 1 } END { exit !found }' <<<"$OUT"; }
# failed TEXT: exit 2, the script's own message, nothing on stdout.
failed() { status 2 && err_has "inventory.py: $1" && [ -z "$OUT" ]; }
# called KEY: the stand-in was called with KEY as its first argument since the log was emptied.
called() { LC_ALL=C awk -v k="$1" 'prev == "--call" && $0 == k { found = 1 } { prev = $0 } END { exit !found }' "$STUB/log"; }
md5_of() { "$PYTHON" -c 'import hashlib, sys; print(hashlib.md5(sys.argv[1].encode()).hexdigest())' "$1"; }
# run2 ARGS...: run against the second machine, whose wp-env home is another one.
run2() { STUB="$W/stub2" WP_ENV_HOME="$W/home2/.wp-env" run "$@"; }
# run3 STUB ARGS...: run against one of the two stand-ins of the third machine.
run3() {
	local stub="$1"
	shift
	STUB="$W/$stub" WP_ENV_HOME="$W/home3/.wp-env" run "$@"
}

# ---- the stand-in for docker ---------------------------------------------------
cat >"$W/stub-docker" <<'STUBDOCKER'
#!/usr/bin/env bash
# Answers from the files in $STUB, and logs every argument on a line of its own.
printf '%s\n' '--call' "$@" >>"$STUB/log"
case "$1" in volume | image | system) key="$1 $2" ;; *) key="$1" ;; esac
if [ -f "$STUB/fail" ] && LC_ALL=C grep -qxF -- "$key" "$STUB/fail"; then
	echo "Cannot connect to the Docker daemon" >&2
	exit 1
fi
case "$key" in
ps) cat "$STUB/ps" ;;
inspect) cat "$STUB/inspect.json" ;;
'volume ls') cat "$STUB/volumes" ;;
'volume inspect') cat "$STUB/volume-inspect.json" ;;
'system df') cat "$STUB/df.json" ;;
'image inspect') LC_ALL=C grep -qxF -- "$3" "$STUB/local-images" ;;
'image ls') cat "$STUB/images.jsonl" ;;
run) cat "$STUB/run.out" ;;
*)
	echo "stub docker: unexpected $*" >&2
	exit 64
	;;
esac
STUBDOCKER
chmod +x "$W/stub-docker"

# ---- the machine ---------------------------------------------------------------
# alpha: a running wp-env environment (md5 name) and a second, container-less one
#   (descriptive name) for the same config file.
# beta: a stopped wp-env environment. gamma: a stopped compose project, and a
#   stopped test database that bin/test-db.sh starts with docker run.
# gone/wt.Tmp: a removed worktree whose environment is left (Compose spells the
#   project without the dot and in lower case).
mkdir -p dev/alpha dev/beta/sub dev/gamma/bin dev/empty
echo '{}' >dev/alpha/.wp-env.json
echo '{}' >dev/beta/.wp-env.json
printf '%s\n' '#!/bin/sh' 'docker run -d --name gamma-phpunit-db mysql:8.0' >dev/gamma/bin/test-db.sh
A="$(md5_of "$REAL/dev/alpha/.wp-env.json")"
A2="wp-env-alpha-${A:0:8}"
B="$(md5_of "$REAL/dev/beta/.wp-env.json")"
GH="$(md5_of "$REAL/gone/wt.Tmp/.wp-env.json")"
G="wp-env-wttmp-${GH:0:8}"
GDIR="wp-env-wt.Tmp-${GH:0:8}"
# An environment named from /tmp/..., where the directory is asked for as /private/tmp/... .
H="$(md5_of /tmp/docker-cleanup-test-gone/wt/.wp-env.json)"
# The same config file, named in the other form from the path with /private: another md5.
H2="$(md5_of /private/tmp/docker-cleanup-test-gone/wt/.wp-env.json)"
HD="wp-env-wt-${H2:0:8}"
U=0123456789abcdef0123456789abcdef
ANON1=a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1
ANON2=b2b2b2b2b2b2b2b2b2b2b2b2b2b2b2b2b2b2b2b2b2b2b2b2b2b2b2b2b2b2b2b2
ANON3=c3c3c3c3c3c3c3c3c3c3c3c3c3c3c3c3c3c3c3c3c3c3c3c3c3c3c3c3c3c3c3c3
DANGLING=sha256:dddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddd
mkdir -p "$HOME/.wp-env/$A" "$HOME/.wp-env/$A2" "$HOME/.wp-env/$GDIR" "$HOME/.wp-env/not-an-environment"
cat >"$HOME/.wp-env/$GDIR/docker-compose.yml" <<COMPOSE
services:
  wordpress:
    volumes: &ref_1
      - >-
        $HOME/.wp-env/$GDIR/WordPress:/var/www/html
      - 'user-home:/home/someone'
      - >-
        $REAL/gone/wt.Tmp/plugin:/var/www/html/wp-content/plugins/plugin
COMPOSE
# The left-over directory of alpha: 3.0MB, 2.5MB of it in two uploaded files. The plugin's own
# uploads directory is not the site's.
mkdir -p "$HOME/.wp-env/$A2/WordPress/wp-content/uploads/2026/12" "$HOME/.wp-env/$A2/tests-WordPress/wp-content/uploads" \
	"$HOME/.wp-env/$A2/WordPress/wp-includes" "$HOME/.wp-env/$A2/WordPress/wp-content/plugins/p/uploads"
head -c 1500000 /dev/zero >"$HOME/.wp-env/$A2/WordPress/wp-content/uploads/2026/12/photo.jpg"
head -c 1000000 /dev/zero >"$HOME/.wp-env/$A2/tests-WordPress/wp-content/uploads/invoice.pdf"
head -c 499990 /dev/zero >"$HOME/.wp-env/$A2/WordPress/wp-includes/version.php"
head -c 10 /dev/zero >"$HOME/.wp-env/$A2/WordPress/wp-content/plugins/p/uploads/readme.txt"
# The directory of the removed worktree: 2000 bytes with the compose file, whatever the length of its paths.
head -c $((2000 - $(LC_ALL=C wc -c <"$HOME/.wp-env/$GDIR/docker-compose.yml"))) /dev/zero >"$HOME/.wp-env/$GDIR/filler"

cat >"$W/machine.py" <<'MACHINE'
import hashlib
import json

home = None  # the home directory of the machine: the script that builds a machine sets it
containers, volumes, images = [], [], []


def container(name, status, image, project=None, workdir=None, holds=(), binds=()):
    labels = {}
    if project:
        labels = {'com.docker.compose.project': project, 'com.docker.compose.service': name,
                  'com.docker.compose.project.working_dir': workdir or '%s/.wp-env/%s' % (home, project)}
    live = status == 'running'
    containers.append({
        'Id': hashlib.sha256(name.encode()).hexdigest(), 'Name': '/' + name, 'Created': '2026-11-01T00:00:00Z',
        'Image': 'sha256:' + hashlib.sha256(image.encode()).hexdigest(),
        'State': {'Status': status, 'Running': live, 'StartedAt': '2026-11-20T00:00:00Z',
                  'FinishedAt': '0001-01-01T00:00:00Z' if live else '2026-11-27T01:02:03Z'},
        'Config': {'Image': image, 'Labels': labels},
        'Mounts': [{'Type': 'volume', 'Name': v, 'Source': '/var/lib/docker/volumes/%s/_data' % v,
                    'Destination': '/var/lib/mysql'} for v in holds]
        + [{'Type': 'bind', 'Source': b, 'Destination': '/mnt'} for b in binds]})


def volume(name, size, project=None, key=None):
    labels = None
    if project:
        labels = {'com.docker.compose.project': project, 'com.docker.compose.volume': key}
    elif len(name) == 64:
        labels = {'com.docker.volume.anonymous': ''}
    volumes.append(({'Name': name, 'CreatedAt': '2026-10-09T00:00:00Z', 'Labels': labels, 'Driver': 'local'},
                    {'Name': name, 'Size': size, 'Links': '0'}))


def image(repository, tag, unique, counted='0', ident=None):
    images.append({'Repository': repository, 'Tag': tag, 'UniqueSize': unique, 'Size': '1GB', 'Containers': counted,
                   'ID': ident or 'sha256:' + hashlib.sha256(('%s:%s' % (repository, tag)).encode()).hexdigest(),
                   'CreatedAt': '2026-12-15 10:00:00 +0900 JST'})


def write(stub):
    """The answers of the stand-in for docker, for the machine built so far."""
    with open(stub + '/ps', 'w') as out:
        out.write(''.join(c['Id'] + '\n' for c in containers))
    with open(stub + '/inspect.json', 'w') as out:
        json.dump(containers, out)
    with open(stub + '/volumes', 'w') as out:
        out.write(''.join(v[0]['Name'] + '\n' for v in volumes))
    with open(stub + '/volume-inspect.json', 'w') as out:
        json.dump([v[0] for v in volumes], out)
    with open(stub + '/df.json', 'w') as out:
        # system df has one row per image: a second tag of an image is not in it
        json.dump({'Images': list({i['ID']: i for i in images}.values()), 'Containers': [],
                   'Volumes': [v[1] for v in volumes], 'BuildCache': []}, out)
    with open(stub + '/images.jsonl', 'w') as out:
        # image ls is given neither the size of an image's own layers nor the count of its
        # containers: the script has to take both from system df
        out.write(''.join(json.dumps(dict(i, UniqueSize='N/A', Containers='N/A')) + '\n' for i in images))
    with open(stub + '/local-images', 'w') as out:
        out.write('busybox:latest\n')
MACHINE

"$PYTHON" -B - "$W/machine.py" "$REAL" "$STUB" "$HOME" "$A" "$B" "$G" "$H" "$HD" <<'FIXTURE' || exit 2
import sys

exec(open(sys.argv[1]).read())
real, stub, home, A, B, G, H, HD = sys.argv[2:10]
A2 = 'wp-env-alpha-' + A[:8]
U = '0123456789abcdef0123456789abcdef'
ANON1, ANON2, ANON3 = 'a1' * 32, 'b2' * 32, 'c3' * 32

# alpha, running, under its md5 name
container(A + '-wordpress-1', 'running', A + '-wordpress', A)
container(A + '-mysql-1', 'running', 'mariadb:lts', A, holds=[A + '_mysql'])
container(A + '-tests-mysql-1', 'running', 'mariadb:lts', A, holds=[A + '_mysql-test'])
container(A + '-cli-1', 'exited', A + '-cli', A)
volume(A + '_mysql', '200MB', A, 'mysql')
volume(A + '_mysql-test', '210MB', A, 'mysql-test')
image(A + '-wordpress', 'latest', '80kB', '1')
image(A + '-cli', 'latest', '27kB', '1')
image(A + '-tests-wordpress', 'latest', '81kB')
# alpha again, no containers, under its descriptive name
volume(A2 + '_mysql', '170MB', A2, 'mysql')
volume(A2 + '_user-home', '9MB', A2, 'user-home')
volume(A2 + '_mysql-test', '100MB', A2, 'mysql-test')
volume(A2 + '_tests-user-home', '10MB', A2, 'tests-user-home')
image(A2 + '-tests-wordpress', 'latest', '2MB')
image(A2 + '-cli', 'latest', '1MB')
# beta, stopped
container(B + '-wordpress-1', 'exited', B + '-wordpress', B)
container(B + '-mysql-1', 'exited', 'mariadb:lts', B, holds=[B + '_mysql'])
container(B + '-tests-mysql-1', 'exited', 'mariadb:lts', B, holds=[B + '_mysql-test'])
volume(B + '_mysql', '180MB', B, 'mysql')
volume(B + '_mysql-test', '185MB', B, 'mysql-test')
image(B + '-wordpress', 'latest', '80kB', '1')
# gamma: a compose project, and a test database outside it
container('gamma-db-1', 'exited', 'mysql:8.0', 'gamma', workdir=real + '/dev/gamma', holds=['gamma_data'])
volume('gamma_data', '250MB', 'gamma', 'data')
container('gamma-phpunit-db', 'exited', 'mysql:8.0', holds=[ANON1, 'phpunit-named'])
volume(ANON1, '700MB')
volume('phpunit-named', '0B')
image('mysql', '8.0', '1GB', '2')
# the environment of a removed worktree
volume(G + '_mysql', '160MB', G, 'mysql')
volume(G + '_mysql-test', '50MB', G, 'mysql-test')
volume(H + '_mysql-test', '5MB', H, 'mysql-test')
volume(HD + '_mysql-test', '7MB', HD, 'mysql-test')
# nothing says what these are
volume(U + '_mysql', '150MB', U, 'mysql')
volume(ANON2, '206MB')
volume('scratch-data', '0B')
volume('shop_database', '21GB', 'shop', 'database')
image('mysql', '8.4', '100MB')
image('busybox', 'latest', '6MB')
image('mirror', '1', '6MB', ident='sha256:' + hashlib.sha256(b'busybox:latest').hexdigest())
# two tags of one image that nothing uses: its layers count once in the totals of their tier
image('twin', 'a', '4MB', ident='sha256:' + hashlib.sha256(b'twin').hexdigest())
image('twin', 'b', '4MB', ident='sha256:' + hashlib.sha256(b'twin').hexdigest())
image('<none>', '<none>', '30MB', ident='sha256:' + 'd' * 64)
image('counted', '1', '5MB', '1')
# running, outside compose
container('live-db', 'running', 'mariadb:lts', holds=[ANON3])
volume(ANON3, '300MB')
image('mariadb', 'lts', '400MB', '4')
write(stub)
FIXTURE
: >"$STUB/run.out"
: >"$STUB/log"
NOLEDGER="$W/no-ledger.json"

# ---- the second machine ----------------------------------------------------------
# What a running project, a record and a mount hold on to.
# shop: a running compose project with a volume that nothing mounts, and a stopped worker that
#   shares a volume with a stopped job outside compose.
# tools: a stopped compose project whose container mounts a volume of its own, one labelled as
#   another project's, and one without a label.
# tool: a repository known only by what containers mount from it.
ANON4=d4d4d4d4d4d4d4d4d4d4d4d4d4d4d4d4d4d4d4d4d4d4d4d4d4d4d4d4d4d4d4d4
LEGACY="sha256:$("$PYTHON" -c 'import hashlib; print(hashlib.sha256(b"oldapp:1").hexdigest())')"
mkdir -p "$W/stub2" dev2/shop dev2/tool "$W/home2/.wp-env/$U"
"$PYTHON" -B - "$W/machine.py" "$REAL" "$W/stub2" "$W/home2" <<'FIXTURE' || exit 2
import sys

exec(open(sys.argv[1]).read())
real, stub, home = sys.argv[2:5]
ANON4 = 'd4' * 32

container('shop-web-1', 'running', 'shop-web', 'shop', workdir=real + '/dev2/shop')
volume('shop_old-data', '3GB', 'shop', 'old-data')
image('shop-web', 'latest', '50MB')
# the job comes first: the volume it shares has no project to its name
container('scratch-job', 'exited', 'mysql:8.0', holds=['handover'])
container('shop-worker-1', 'exited', 'shop-web', 'shop', workdir=real + '/dev2/shop', holds=['handover'])
volume('handover', '40MB')
container('idle-db', 'paused', 'mysql:8.0', holds=[ANON4])
volume(ANON4, '90MB')
container('tools-backup-1', 'exited', 'mysql:8.0', 'tools', workdir='/gone/tools',
          holds=['tools_cache', 'depot_data', 'loose-dump'])
volume('tools_cache', '5MB', 'tools', 'cache')
volume('depot_data', '21GB', 'depot', 'data')
volume('loose-dump', '2GB')
# made from a tag that has moved on: the image it runs has no name left
container('legacy-1', 'exited', 'oldapp:1')
image('<none>', '<none>', '10MB', ident='sha256:' + hashlib.sha256(b'oldapp:1').hexdigest())
image('mysql', '8.0', '1GB', '5')
# Docker Desktop writes /host_mnt in front of what it mounts from this computer
container('tool-db', 'exited', 'mysql:8.0', binds=['/host_mnt' + real + '/dev2/tool/data'])
container('stack-app-1', 'exited', 'mysql:8.0', 'stack', workdir='/somewhere/else', binds=[real + '/dev2/tool/public'])
write(stub)
FIXTURE
: >"$W/stub2/run.out"

# ---- the third machine, twice ------------------------------------------------------
# north and south: two stopped compose projects whose containers share a volume without a label
#   and an anonymous one. south's container also mounts a volume labelled as north's.
# Images that nothing uses: one that wp-env built, and two that only look like it, one under a
#   namespace and one with a dot where the project name would be. A tests volume labelled with
#   such a dotted name.
# The two stand-ins hold the same machine: stub3 lists north's container first, stub4 south's.
ANON5=e5e5e5e5e5e5e5e5e5e5e5e5e5e5e5e5e5e5e5e5e5e5e5e5e5e5e5e5e5e5e5e5
mkdir -p dev3/north dev3/south "$W/home3/.wp-env"
# third STUB FIRST SECOND: the machine, with the container of FIRST listed before that of SECOND.
third() {
	mkdir -p "$W/$1"
	"$PYTHON" -B - "$W/machine.py" "$REAL" "$W/$1" "$W/home3" "$2" "$3" <<'FIXTURE' || exit 2
import sys

exec(open(sys.argv[1]).read())
real, stub, home = sys.argv[2:5]
ANON5 = 'e5' * 32

for name in sys.argv[5:7]:
    container(name + '-app-1', 'exited', 'mysql:8.0', name, workdir='%s/dev3/%s' % (real, name),
              holds=['pool', ANON5] + (['north_data'] if name == 'south' else []))
volume('pool', '10MB')
volume(ANON5, '5MB')
volume('north_data', '1MB', 'north', 'data')
image('mysql', '8.0', '1GB', '2')
image('wp-env-shop-0123abcd-wordpress', 'latest', '80kB')
image('wp-env-prod/foo-12345678-wordpress', 'latest', '300MB')
image('wp-env-foo.bar-12345678-wordpress', 'latest', '70MB')
volume('oldsite_mysql-test', '3MB', 'wp-env-old.site-89abcdef', 'mysql-test')
write(stub)
FIXTURE
	: >"$W/$1/run.out"
}
third stub3 north south
third stub4 south north

# ---- all -------------------------------------------------------------------------
run all --known "$NOLEDGER" --root "$W/dev"
t() { status 0 && row disposable volume "${A2}_mysql-test" 'wp-env tests data (mysql-test)' && row disposable volume "${A2}_tests-user-home"; }
expect "all: the tests volumes of an environment without containers are disposable" t
t() { row disposable image "${A2}-tests-wordpress:latest" 'built by wp-env' && row disposable image "${A2}-cli:latest"; }
expect "all: its images that no container uses are disposable" t
expect "all: an untagged image that no container uses is disposable" row disposable image "$DANGLING" 'untagged'
t() { row ask volume "${A2}_mysql" 'data of the project (mysql)' && row ask volume "${A2}_user-home"; }
expect "all: the development volumes of a known project are asked about" t
t() { row ask container "${B}-mysql-1" "exited since 2026-11-27; holds ${B}_mysql" && row ask volume "${B}_mysql" "attached to stopped container ${B}-mysql-1"; }
expect "all: a stopped environment is asked about, container and volume" t
expect "all: a tests volume that a stopped container holds is not disposable" row ask volume "${B}_mysql-test" 'free only once that is removed'
t() { row ask container gamma-db-1 && row ask volume gamma_data; }
expect "all: a compose project is known by its working_dir" t
t() { row unknown container gamma-phpunit-db 'holds a1a1a1a1a1a1' && row unknown volume "$ANON1" 'docker rm -v takes it along'; }
expect "all: a stopped container outside compose is unknown, with its anonymous volume" t
t() { row unknown volume "${G}_mysql" && row disposable volume "${G}_mysql-test"; }
expect "all: an environment whose source is gone: development data unknown, tests data disposable" t
expect "all: a project that matches no config file is unknown" row unknown volume "${U}_mysql"
t() { row unknown volume "$ANON2" 'anonymous, unattached, created 2026-10-09: look inside with peek' && row unknown volume scratch-data 'no compose label'; }
expect "all: unattached volumes of no project are unknown" t
expect "all: a pulled image that no container uses is unknown" row unknown image mysql:8.4 'no container uses it'
expect "all: a second tag of one image is listed, though docker system df leaves it out" row unknown image mirror:1 'the same image is also tagged busybox:latest'
t() { status 0 && ! named busybox:latest; }
expect "all: an image peek looks with is not offered" t
expect "all: the totals count the unknown tier, and two tags of one image once" out_line '# unknown: 1 container, 7 volume, 4 image, 1 wpenv-dir; volumes 22.2GB, images 110.0MB (their own layers only), wp-env directories 2.0kB'
t() { row ask wpenv-dir "$A2" 'no containers' && row unknown wpenv-dir "$GDIR"; }
expect "all: the directories in the wp-env home are listed under the directory's own name" t
KEPT='files wp-env keeps for this environment (WordPress, plugins, possibly uploads), no containers'
expect "all: a wp-env directory has its size, and what is under wp-content/uploads" out_line "$(printf 'ask\twpenv-dir\t%s\t3.0MB\t%s\t%s; uploads: 2 files, 2.5MB' "$A2" "$A2" "$KEPT")"
expect "all: a wp-env directory without uploaded files says so" out_line "$(printf 'unknown\twpenv-dir\t%s\t2.0kB\t%s\t%s; no uploads' "$GDIR" "$G" "$KEPT")"
expect "all: the totals count the wp-env directories of a tier" out_line '# ask: 4 container, 5 volume, 1 wpenv-dir; volumes 794.0MB, images 0B (their own layers only), wp-env directories 3.0MB'
t() { out_has '# keep: ' && ! LC_ALL=C grep -q '^# keep: .*wp-env directories' <<<"$OUT"; }
expect "all: the directories of the tier keep are not walked when they are not listed" t
t() { status 0 && ! named not-an-environment; }
expect "all: another directory in the wp-env home is not listed" t
t() { status 0 && ! named "${A}_mysql" && ! named live-db && out_line '# rows of the tier keep are counted above, not listed (--show-keep)'; }
expect "all: rows of the tier keep are not listed" t
expect "all: the second name of one config file is noted" out_line "$(printf 'project\t%s\tno-containers\t%s/dev/alpha/.wp-env.json (config path)\t2 environments for one config file: %s; wp-env does not use this one while %s has a directory in the wp-env home' "$A2" "$W" "$A" "$A")"
expect "all: a source that is gone is noted, from the compose file wp-env wrote" out_line "$(printf 'project\t%s\tno-containers\t%s/gone/wt.Tmp/plugin (docker-compose.yml in the wp-env home)\tthe source is no longer on disk' "$G" "$REAL")"
expect "all: the totals count each tier" out_line '# disposable: 5 volume, 3 image; volumes 172.0MB, images 33.0MB (their own layers only)'

mkdir "$HOME/.wp-env/$GDIR/locked" && echo x >"$HOME/.wp-env/$GDIR/locked/file" && chmod 000 "$HOME/.wp-env/$GDIR/locked"
if ls "$HOME/.wp-env/$GDIR/locked" >/dev/null 2>&1; then
	echo "  skip - a wp-env directory that cannot be read in full (this user reads a directory of mode 000)"
else
	run all --known "$NOLEDGER" --root "$W/dev"
	expect "all: a wp-env directory that cannot be read in full says so" out_line "$(printf 'unknown\twpenv-dir\t%s\t2.0kB\t%s\t%s; no uploads; could not read 1 of its directories or files: it holds more than this' "$GDIR" "$G" "$KEPT")"
fi
chmod 700 "$HOME/.wp-env/$GDIR/locked" && rm -r "$HOME/.wp-env/$GDIR/locked"

run all --known "$NOLEDGER" --root "$W/dev" --show-keep
t() { status 0 && row keep container "${A}-mysql-1" running && row keep volume "${A}_mysql" "attached to running container ${A}-mysql-1"; }
expect "all --show-keep: what runs, and what it holds, is kept" t
t() { row keep container "${A}-cli-1" 'its project has running containers' && row keep image "${A}-tests-wordpress:latest" 'its project has running containers'; }
expect "all --show-keep: everything of a running project is kept" t
expect "all --show-keep: an image is kept for a stopped container that names it without a tag" row keep image "${B}-wordpress:latest" "used by 1 container(s), such as ${B}-wordpress-1"
expect "all --show-keep: an image is kept when only docker's count says it is used" row keep image counted:1 'docker counts 1 container(s) that use it'
t() { row keep container live-db running && row keep volume "$ANON3" 'attached to running container live-db'; }
expect "all --show-keep: a running container outside compose keeps its anonymous volume" t
t() { row keep image busybox:latest 'peek needs busybox:latest or alpine:latest here, and pulls nothing' && row keep image busybox:latest 'the same image is also tagged mirror:1'; }
expect "all --show-keep: an image peek looks with is kept, and its second tag is named" t
t() { out_line "$(printf 'keep\twpenv-dir\t%s\t0B\t%s\tits project has running containers; no uploads' "$A" "$A")" && LC_ALL=C grep -q '^# keep: .*, wp-env directories 0B$' <<<"$OUT"; }
expect "all --show-keep: the directories of the tier keep are walked when they are listed" t

run2 all --known "$NOLEDGER" --root "$W/dev2" --show-keep
t() { status 0 && row keep container idle-db paused && row keep volume "$ANON4" 'attached to paused container idle-db'; }
expect "all --show-keep: a paused container is not a stopped one, and keeps its volume" t
expect "all --show-keep: a volume of a running project that nothing mounts is kept" row keep volume shop_old-data 'its project has running containers'
t() { row unknown container scratch-job 'holds handover' && row keep container shop-worker-1 && row keep volume handover 'attached to stopped container shop-worker-1, which is kept'; }
expect "all --show-keep: of the containers that share a volume, the one that is kept decides" t
t() { row unknown container legacy-1 && row keep image "$LEGACY" 'used by 1 container(s), such as legacy-1'; }
expect "all --show-keep: an image whose tag has moved on is kept for the container that still runs it" t
t() { row unknown wpenv-dir "$U" && ! named "$GDIR" && ! named "$A2"; }
expect "all --show-keep: WP_ENV_HOME names the wp-env home" t

run2 repo --known "$NOLEDGER" "$W/dev2/tool"
t() { status 0 && out_line "$(printf 'container\ttool-db\tmounts %s/dev2/tool/data' "$REAL")" && row ask container tool-db; }
expect "repo: a container that mounts a directory of the repository belongs to it, without /host_mnt" t
t() { out_has "$(printf 'project\tstack\tstopped\t')" && row ask container stack-app-1; }
expect "repo: a project whose container mounts a directory of the repository belongs to it" t

# A volume without a label belongs with every repository that has a container mounting it,
# whichever of those containers docker lists first.
run2 repo --known "$NOLEDGER" "$W/dev2/shop"
t() { status 0 && row keep container shop-worker-1 && row keep volume handover 'attached to stopped container shop-worker-1, which is kept'; }
expect "repo: a volume without a label is listed for the project that mounts it, though a container outside compose is listed first" t
for stub in stub3 stub4; do
	case "$stub" in stub3) first=north ;; *) first=south ;; esac
	run3 "$stub" repo --known "$NOLEDGER" "$W/dev3/south"
	t() { status 0 && row unknown volume pool 'attached to stopped container north-app-1: free only once that is removed' && row unknown volume "$ANON5" 'docker rm -v takes it along'; }
	expect "repo: the volumes two projects share are listed for south ($first's container is listed first)" t
	t() { status 0 && ! named north_data && row ask container south-app-1 'holds pool, e5e5e5e5e5e5, north_data'; }
	expect "repo: a volume labelled as north's is not listed for south, whose container names it ($first's container is listed first)" t
	run3 "$stub" repo --known "$NOLEDGER" "$W/dev3/north"
	t() { status 0 && row unknown volume pool 'attached to stopped container south-app-1: free only once that is removed' && row unknown volume "$ANON5" 'docker rm -v takes it along' && row unknown volume north_data; }
	expect "repo: the same volumes are listed for north, with its labelled one ($first's container is listed first)" t
done

run3 stub3 all --known "$NOLEDGER" --root "$W/dev3"
t() { status 0 && row unknown image wp-env-prod/foo-12345678-wordpress:latest 'no container uses it' && ! out_has "$(printf 'project\twp-env-prod/')"; }
expect "all: an image under a namespace is not a wp-env image, whatever its name ends with" t
expect "all: the wp-env image beside it is one" row disposable image wp-env-shop-0123abcd-wordpress:latest 'built by wp-env'
t() { row unknown image wp-env-foo.bar-12345678-wordpress:latest 'no container uses it' && ! out_has "$(printf 'project\twp-env-foo.bar')"; }
expect "all: an image with a dot where the project name would be is not a wp-env image" t
expect "all: a tests volume labelled with such a name is not wp-env tests data" row unknown volume oldsite_mysql-test 'data of the project (mysql-test), unattached'

# ---- repo ------------------------------------------------------------------------
run repo --known "$NOLEDGER" "$W/dev/alpha"
t() { status 0 && out_has "$(printf 'project\t%s\trunning\t' "$A")" && out_has "$(printf 'project\t%s\tno-containers\t' "$A2")"; }
expect "repo: both environments of the config file are found, by the resolved path too" t
expect "repo: of a pair, the md5 name with a directory in the wp-env home is the one wp-env uses" out_line "$(printf 'project\t%s\trunning\t%s/dev/alpha/.wp-env.json (config path)\t2 environments for one config file: %s; wp-env uses this one (its directory is in the wp-env home)' "$A" "$W" "$A2")"
expect "repo: of a pair, the other name is the one wp-env does not use" out_line "$(printf 'project\t%s\tno-containers\t%s/dev/alpha/.wp-env.json (config path)\t2 environments for one config file: %s; wp-env does not use this one while %s has a directory in the wp-env home' "$A2" "$W" "$A" "$A")"
t() { row keep volume "${A}_mysql-test" && row disposable volume "${A2}_mysql-test" && row ask volume "${A2}_mysql"; }
expect "repo: the running environment is kept, the left-over one is sorted" t
t() { status 0 && ! named "${B}_mysql" && ! named "$ANON2" && ! named mysql:8.4; }
expect "repo: nothing of another repository is listed" t
t() { out_line "$(printf 'ask\twpenv-dir\t%s\t3.0MB\t%s\t%s; uploads: 2 files, 2.5MB' "$A2" "$A2" "$KEPT")" && out_line '# ask: 2 volume, 1 wpenv-dir; volumes 179.0MB, images 0B (their own layers only), wp-env directories 3.0MB'; }
expect "repo: the wp-env directories of the repository have their size, and the totals count them" t
expect "repo: the rest of the machine is counted" out_line '# not shown: 31 other objects on this machine. They are for the machine-wide pass (inventory.py all), not for this one'
expect "repo: unattached volumes of no project are left to the machine-wide pass" out_line '# for the machine-wide pass: 2 unattached volumes on this machine belong to no project. Look at them now (inventory.py all, then peek) only if this repository starts a database with docker run'

run repo --known "$NOLEDGER" "$W/dev/gamma"
t() { status 0 && out_line "$(printf 'container\tgamma-phpunit-db\tnamed in %s/dev/gamma/bin/test-db.sh:2' "$W")"; }
expect "repo: a container that a script of the repository names belongs to it" t
t() { row ask container gamma-phpunit-db && row ask volume "$ANON1" 'docker rm -v takes it along' && row ask volume gamma_data; }
expect "repo: that container and its anonymous volume are asked about, not unknown" t

run repo --known "$NOLEDGER" "$W/gone/wt.Tmp"
t() { status 0 && out_has "$(printf 'project\t%s\tno-containers\t%s/gone/wt.Tmp/.wp-env.json (config path)\tthe source is no longer on disk' "$G" "$W")"; }
expect "repo: a directory that is gone still names its environment" t
t() { row ask volume "${G}_mysql" && row disposable volume "${G}_mysql-test" && row ask wpenv-dir "$GDIR"; }
expect "repo: that environment is sorted as a known one" t

run repo --known "$NOLEDGER" "$W/dev/empty"
t() { status 0 && out_line '# nothing in Docker belongs to these directories'; }
expect "repo: a directory with nothing in Docker says so" t

ln -s "$W/dev/alpha" "$W/link-alpha"
run repo --known "$NOLEDGER" "$W/link-alpha"
t() { status 0 && row disposable volume "${A2}_mysql-test" && row keep volume "${A}_mysql"; }
expect "repo: a symbolic link to the repository finds its environments" t
run repo --known "$NOLEDGER" /private/tmp/docker-cleanup-test-gone/wt
t() { status 0 && row disposable volume "${H}_mysql-test"; }
expect "repo: a path under /private finds the environment named from the path without it" t
expect "repo: names from two spellings of one path are not a pair that wp-env chooses between" out_line "$(printf 'project\t%s\tno-containers\t/private/tmp/docker-cleanup-test-gone/wt/.wp-env.json (config path)\t2 environments for one config file: %s; the source is no longer on disk' "$HD" "$H")"

mv "$HOME/.wp-env/$A" "$W/aside"
run repo --known "$NOLEDGER" "$W/dev/alpha"
mv "$W/aside" "$HOME/.wp-env/$A"
VERSIONS='no directory of the md5 name in the wp-env home: wp-env 11.10 and later uses the name that starts with wp-env-, 11.4 and earlier the md5 name'
t() { status 0 && out_line "$(printf 'project\t%s\trunning\t%s/dev/alpha/.wp-env.json (config path)\t2 environments for one config file: %s; %s' "$A" "$W" "$A2" "$VERSIONS")" && out_line "$(printf 'project\t%s\tno-containers\t%s/dev/alpha/.wp-env.json (config path)\t2 environments for one config file: %s; %s' "$A2" "$W" "$A" "$VERSIONS")"; }
expect "repo: of a pair without the directory of the md5 name, the wp-env version decides" t

if git init -q "$W/dev/beta" >/dev/null 2>&1; then
	cd "$W/dev/beta/sub" || exit 2
	run repo --known "$NOLEDGER"
	cd "$W" || exit 2
	t() { status 0 && row ask container "${B}-mysql-1" && row keep image "${B}-wordpress:latest"; }
	expect "repo: without a directory, the git work tree around the current directory" t
else
	echo "  skip - repo without a directory (git init failed)"
fi

# ---- the ledger ------------------------------------------------------------------
ledger() { printf '{"entries": [%s]}\n' "$1" >"$W/known.json"; }
entry() { printf '{"kind": "%s", "name": "%s", "verdict": "%s", "note": "%s"}' "$1" "$2" "$3" "${4-a note}"; }

run all --known "$NOLEDGER" --root "$W/dev"
expect "ledger: without an entry, a volume of an unknown project is unknown" row unknown volume shop_database
ledger "$(entry project shop keep 'the client site')"
run all --known "$W/known.json" --root "$W/dev" --show-keep
expect "ledger: a project recorded keep keeps its volumes" row keep volume shop_database 'recorded keep: the client site'
ledger "$(entry container gamma-phpunit-db disposable 'PHPUnit database')"
run all --known "$W/known.json" --root "$W/dev"
t() { row disposable container gamma-phpunit-db 'recorded disposable: PHPUnit database; exited since 2026-11-27' && row disposable volume "$ANON1"; }
expect "ledger: a container recorded disposable takes its anonymous volume along" t
expect "ledger: a named volume of that container is still asked about" row ask volume phpunit-named 'the record that makes its container disposable does not cover it'
ledger "$(entry container gamma-phpunit-db disposable), $(entry volume phpunit-named disposable 'a cache')"
run all --known "$W/known.json" --root "$W/dev"
expect "ledger: a named volume goes with its container when it is recorded disposable itself" row disposable volume phpunit-named 'free only once that is removed'
ledger "$(entry project "$B" disposable), $(entry volume "${B}_mysql" keep 'real orders')"
run all --known "$W/known.json" --root "$W/dev" --show-keep
t() { row disposable container "${B}-tests-mysql-1" && row disposable volume "${B}_mysql-test" && row keep volume "${B}_mysql" 'recorded keep: real orders'; }
expect "ledger: a keep wins over a disposable" t
ledger "$(entry volume "${A}_mysql" disposable), $(entry project "$A" disposable)"
run all --known "$W/known.json" --root "$W/dev" --show-keep
t() { row keep volume "${A}_mysql" 'attached to running container' && row keep container "${A}-cli-1" 'its project has running containers'; }
expect "ledger: a disposable does not release what runs" t
t() { row keep image "${A}-tests-wordpress:latest" 'its project has running containers' && row keep wpenv-dir "$A" 'its project has running containers'; }
expect "ledger: nor the unused image and the directory of a running environment" t
ledger "$(entry project shop disposable), $(entry volume shop_old-data disposable)"
run2 all --known "$W/known.json" --root "$W/dev2" --show-keep
expect "ledger: nor a volume of a running project that nothing mounts" row keep volume shop_old-data 'its project has running containers'
ledger "$(entry project tools disposable 'throw-away tooling')"
run2 all --known "$W/known.json" --root "$W/dev2"
t() { row disposable container tools-backup-1 'recorded disposable: throw-away tooling' && row disposable volume tools_cache 'free only once that is removed'; }
expect "ledger: a project recorded disposable takes the volumes labelled as its own along" t
expect "ledger: not a volume labelled as another project's that its container mounts" row ask volume depot_data 'the record that makes its container disposable does not cover it'
expect "ledger: nor a named volume without a label that its container mounts" row ask volume loose-dump 'the record that makes its container disposable does not cover it'
ledger "$(entry project tools keep 'the tooling')"
run2 all --known "$W/known.json" --root "$W/dev2" --show-keep
t() { row keep container tools-backup-1 'recorded keep: the tooling' && row keep volume tools_cache 'recorded keep: the tooling'; }
expect "ledger: a project recorded keep keeps its container and the volume labelled as its own" t
t() { row keep volume loose-dump 'attached to stopped container tools-backup-1, which is kept' && row keep volume depot_data 'attached to stopped container tools-backup-1, which is kept'; }
expect "ledger: the other volumes that container mounts are kept as its mounts, not as recorded for the project" t
ledger "$(entry image busybox disposable 'alpine is here too')"
run all --known "$W/known.json" --root "$W/dev"
expect "ledger: an image peek looks with goes when it is recorded disposable" row disposable image busybox:latest 'recorded disposable: alpine is here too'

printf '{"entries": [' >"$W/known.json"
: >"$STUB/log"
run all --known "$W/known.json" --root "$W/dev"
t() { failed "$W/known.json: cannot be read as JSON" && [ ! -s "$STUB/log" ]; }
expect "ledger: one that cannot be read stops the run before docker is asked" t
ledger "$(entry network shop keep)"
run repo --known "$W/known.json" "$W/dev/alpha"
expect "ledger: an entry of another kind stops the run" failed "$W/known.json: entry 1: kind must be one of project, container, volume, image, database"
ledger "$(entry volume "$ANON2" disposable)"
run recheck --known "$W/known.json" "volume:$ANON2"
expect "ledger: an anonymous volume's id is not accepted as a name" failed "$W/known.json: entry 1: an id is not a stable name"
ledger "$(entry project shop keep), $(entry project shop disposable)"
run all --known "$W/known.json"
expect "ledger: an entry recorded twice stops the run, and says to correct the file" failed "$W/known.json: entry 2: project shop is recorded twice. Correct that entry in the file, or take it out: no command runs before the ledger reads"
ledger "$(entry project Shop.V2 keep)"
run all --known "$W/known.json" --root "$W/dev"
expect "ledger: a project name that no project can have stops the run, and says to correct the file" failed "$W/known.json: entry 1: not a name Docker Compose gives a project (lower case letters, digits, - and _). The owner column has the name to record: shopv2. Correct that entry in the file, or take it out: no command runs before the ledger reads"
cp "$W/known.json" "$W/known.before"
run record --known "$W/known.json" project shopv2 keep --note 'the name of the owner column'
t() { failed "$W/known.json: entry 1: not a name Docker Compose gives a project" && cmp -s "$W/known.json" "$W/known.before"; }
expect "ledger: record does not get past such an entry either, and leaves the file as it was" t
expect "ledger: nor does record leave a lock file beside a ledger it could not read" [ ! -e "$W/known.json.lock" ]

# A ledger that is there but out of reach is not "no ledger yet": its keeps would be dropped.
ledger "$(entry project "$A2" keep 'still needed')"
mkdir "$W/ledgers" && cp "$W/known.json" "$W/ledgers/known.json" && ln -s "$W/ledgers" "$W/ledger-link"
run recheck --known "$W/ledger-link/known.json" "volume:${A2}_mysql-test"
t() { status 1 && out_has 'recorded keep: still needed'; }
expect "ledger: one behind a link is read" t
mv "$W/ledgers" "$W/ledgers-away"
: >"$STUB/log"
run recheck --known "$W/ledger-link/known.json" "volume:${A2}_mysql-test"
t() { failed "$W/ledger-link/known.json: cannot be reached: $W/ledger-link is a link to something that is not there" && [ ! -s "$STUB/log" ]; }
expect "ledger: one behind a link to nothing stops the run before docker is asked" t
run record --known "$W/ledger-link/known.json" volume scratch-data keep --note 'while the link leads nowhere'
t() { failed "$W/ledger-link/known.json: cannot be reached: $W/ledger-link is a link to something that is not there" && [ ! -e "$W/ledgers" ]; }
expect "ledger: record stops there with the same message, and makes nothing where the link points" t
mv "$W/ledgers-away" "$W/ledgers"
run recheck --known "$W/known.json/known.json" "volume:${A2}_mysql-test"
expect "ledger: a file where its directory should be stops the run" failed "$W/known.json/known.json: cannot be read (Not a directory)"
chmod 000 "$W/ledgers"
if ls "$W/ledgers" >/dev/null 2>&1; then
	echo "  skip - a ledger in a directory that cannot be entered (this user reads a directory of mode 000)"
else
	run recheck --known "$W/ledgers/known.json" "volume:${A2}_mysql-test"
	expect "ledger: one in a directory that cannot be entered stops the run" failed "$W/ledgers/known.json: cannot be read (Permission denied)"
fi
chmod 700 "$W/ledgers"

# ---- recheck ---------------------------------------------------------------------
run recheck --known "$NOLEDGER" "volume:${A2}_mysql-test" "image:${A2}-cli" "wpenv-dir:$GDIR" container:gamma-phpunit-db
t() { status 0 && out_has "$(printf 'ok\tvolume\t%s_mysql-test\t' "$A2")" && out_has "$(printf 'ok\timage\t%s-cli\t' "$A2")" && out_has "$(printf 'ok\twpenv-dir\t%s\t' "$GDIR")" && out_has "$(printf 'ok\tcontainer\tgamma-phpunit-db\t')"; }
expect "recheck: names that may still go are ok, an image without its :latest too" t
expect "recheck: a wp-env directory is not walked" out_line "$(printf 'ok\twpenv-dir\t%s\t%s' "$GDIR" "$KEPT")"
run recheck --known "$NOLEDGER" "volume:${A2}_mysql" "volume:${A}_mysql" "wpenv-dir:$A"
t() { status 1 && out_has "$(printf 'ok\tvolume\t%s_mysql\t' "$A2")" && out_line "$(printf 'REFUSED\tvolume\t%s_mysql\tattached to running container %s-mysql-1' "$A" "$A")" && out_line "$(printf 'REFUSED\twpenv-dir\t%s\tits project has running containers' "$A")"; }
expect "recheck: what is kept is refused, the others stay ok" t
run recheck --known "$NOLEDGER" "container:${B}-wordpress-1" "volume:${B}_mysql" "volume:${B}_mysql-test" "image:${B}-wordpress"
t() { status 1 && out_has "$(printf 'ok\tcontainer\t%s-wordpress-1\t' "$B")" && out_has "$(printf 'ok\tvolume\t%s_mysql\t' "$B")" && out_has "$(printf 'ok\tvolume\t%s_mysql-test\t' "$B")" && out_line "$(printf 'REFUSED\timage\t%s-wordpress\tused by 1 container(s), such as %s-wordpress-1' "$B" "$B")"; }
expect "recheck: of a stopped environment, the image is refused while its stopped container is there" t
run recheck --known "$NOLEDGER" volume:removed_meanwhile
t() { status 1 && out_line "$(printf 'REFUSED\tvolume\tremoved_meanwhile\tnot there (already removed, or another name)')"; }
expect "recheck: a name that is not there is refused" t
run recheck --known "$NOLEDGER" container:gamma-phpunit-db "volume:$ANON1" "volume:$ANON3"
t() { status 1 && out_has "$(printf 'ok\tcontainer\tgamma-phpunit-db\t')" && out_has "$(printf 'ok\tvolume\t%s\tattached to stopped container gamma-phpunit-db' "$ANON1")" && out_line "$(printf 'REFUSED\tvolume\t%s\tattached to running container live-db' "$ANON3")"; }
expect "recheck: the anonymous volume of a stopped container is ok with it, that of a running one is refused" t
# recheck reads the list, not what a volume holds: a database record is for peek.
ledger "$(entry database wordpress_test keep 'a copy to keep')"
run recheck --known "$W/known.json" container:gamma-phpunit-db "volume:$ANON1"
t() { status 0 && out_has "$(printf 'ok\tcontainer\tgamma-phpunit-db\t')" && out_has "$(printf 'ok\tvolume\t%s\t' "$ANON1")"; }
expect "recheck: a database recorded keep does not refuse the volume that may hold it" t
ledger "$(entry project "$A2" keep 'still needed')"
run recheck --known "$W/known.json" "volume:${A2}_mysql-test"
t() { status 1 && out_line "$(printf 'REFUSED\tvolume\t%s_mysql-test\trecorded keep: still needed' "$A2")"; }
expect "recheck: a keep recorded since the listing refuses" t
run recheck --known "$W/known.json" "image:${A2}-cli" "wpenv-dir:$A2"
t() { status 1 && out_line "$(printf 'REFUSED\timage\t%s-cli\trecorded keep: still needed' "$A2")" && out_line "$(printf 'REFUSED\twpenv-dir\t%s\trecorded keep: still needed' "$A2")"; }
expect "recheck: a project recorded keep keeps its image and its directory" t
ledger "$(entry project "$B" keep 'paused work')"
run recheck --known "$W/known.json" "container:${B}-mysql-1"
t() { status 1 && out_line "$(printf 'REFUSED\tcontainer\t%s-mysql-1\trecorded keep: paused work' "$B")"; }
expect "recheck: a project recorded keep keeps its stopped containers" t
ledger "$(entry image mysql:8.4 keep 'the client stack needs it')"
run recheck --known "$W/known.json" image:mysql:8.4
t() { status 1 && out_line "$(printf 'REFUSED\timage\tmysql:8.4\trecorded keep: the client stack needs it')"; }
expect "recheck: an image recorded keep with its tag is kept" t
ledger "$(entry image mysql keep 'every tag')"
run recheck --known "$W/known.json" image:mysql:8.4
t() { status 1 && out_line "$(printf 'REFUSED\timage\tmysql:8.4\trecorded keep: every tag')"; }
expect "recheck: an image recorded keep without a tag is kept in every tag" t
run recheck --known "$NOLEDGER" image:mirror:1
t() { status 0 && out_has "$(printf 'ok\timage\tmirror:1\t')"; }
expect "recheck: a second tag of an image is found" t
run recheck --known "$NOLEDGER" image:busybox:latest
t() { status 1 && out_line "$(printf 'REFUSED\timage\tbusybox:latest\tpeek needs busybox:latest or alpine:latest here, and pulls nothing; the same image is also tagged mirror:1')"; }
expect "recheck: an image peek looks with is refused" t
run recheck --known "$NOLEDGER" "${A2}_mysql-test"
expect "recheck: a name without its kind is a usage error" failed "${A2}_mysql-test: write <kind>:<name>"

# ---- docker fails ----------------------------------------------------------------
echo 'system df' >"$STUB/fail"
run all --known "$NOLEDGER" --root "$W/dev"
expect "docker fails: all prints no partial list" failed 'docker system df failed (exit 1): Cannot connect to the Docker daemon'
echo 'ps' >"$STUB/fail"
run repo --known "$NOLEDGER" "$W/dev/alpha"
expect "docker fails: repo does not say that nothing belongs to the directory" failed 'docker ps -aq failed (exit 1): Cannot connect to the Docker daemon'
echo 'image ls' >"$STUB/fail"
run all --known "$NOLEDGER" --root "$W/dev"
expect "docker fails: a failed image ls does not read as no images" failed 'docker image ls failed (exit 1)'
echo 'volume inspect' >"$STUB/fail"
run recheck --known "$NOLEDGER" "volume:${A2}_mysql-test"
expect "docker fails: recheck is exit 2, with no ok line" failed 'docker volume inspect failed (exit 1)'
rm "$STUB/fail"
cp "$STUB/inspect.json" "$W/inspect.keep"
echo 'not json' >"$STUB/inspect.json"
run all --known "$NOLEDGER" --root "$W/dev"
expect "docker fails: an answer that is not JSON stops the run" failed 'docker inspect did not print JSON'
echo '{}' >"$STUB/inspect.json"
run all --known "$NOLEDGER" --root "$W/dev"
expect "docker fails: JSON of another shape stops the run" failed 'docker inspect printed JSON of another shape than expected'
cp "$W/inspect.keep" "$STUB/inspect.json"
cp "$STUB/df.json" "$W/df.keep"
echo '{"Images": [], "Volumes": ["text"]}' >"$STUB/df.json"
run recheck --known "$NOLEDGER" "volume:${A2}_mysql-test"
expect "an error nobody foresaw is exit 2 in recheck, never its verdict 1" failed 'unexpected AttributeError'
cp "$W/df.keep" "$STUB/df.json"
DOCKER_CLEANUP_DOCKER="$W/no-such-docker" run all --known "$NOLEDGER" --root "$W/dev"
expect "docker fails: a docker that is not installed stops the run" failed "cannot run $W/no-such-docker"
ledger "$(entry project shop keep)"
WP_ENV_HOME="$W/known.json" run all --known "$NOLEDGER" --root "$W/dev"
expect "a wp-env home that cannot be listed stops the run: its directories would go unlisted" failed "$W/known.json: the wp-env home cannot be listed (Not a directory)"
WP_ENV_HOME="$W/no-such-home" run all --known "$NOLEDGER" --root "$W/dev"
t() { status 0 && out_has '# unknown: ' && ! LC_ALL=C grep -q "$(printf '\twpenv-dir\t')" <<<"$OUT"; }
expect "a wp-env home that is not there is a machine without wp-env directories" t

# ---- peek ------------------------------------------------------------------------
printf '0\td\t1760000000\tmysql\n0\tf\t1760000000\tibdata1\n0\td\t1763000000\twordpress_test\n0\td\t1763000000\ttests@002dwordpress\n0\td\t1760000000\t#innodb_temp\n0\tend\n1\tend\n2\td\t1763000000\twp-content\n2\tf\t1750000000\tindex.php\n2\tend\n' >"$STUB/run.out"
: >"$STUB/log"
run peek --known "$NOLEDGER" "$ANON2" scratch-data gamma_data
t() { status 0 && out_line "$(printf 'peek\t%s\tmysql\tdatabases=tests-wordpress,wordpress_test\tnewest=2025-11-13\tnot recorded: tests-wordpress, wordpress_test' "$ANON2")"; }
expect "peek: a MySQL data directory is shown as its databases, with their real names" t
expect "peek: an empty volume says so" out_line "$(printf 'peek\tscratch-data\tempty\t-\tnewest=-\tnothing in it')"
expect "peek: other volumes show their top level" out_line "$(printf 'peek\tgamma_data\tfiles\tentries=2\tnewest=2025-11-13\twp-content/, index.php')"
mounts() { LC_ALL=C awk 'prev == "-v" { print } { prev = $0 }' "$STUB/log"; }
t() {
	local m
	m="$(mounts)"
	[ "$(LC_ALL=C grep -c ':ro$' <<<"$m")" -eq 3 ] && [ "$(LC_ALL=C grep -c '' <<<"$m")" -eq 3 ] && LC_ALL=C grep -qxF -- "$ANON2:/v/0:ro" <<<"$m"
}
expect "peek: every volume is mounted read-only" t
flags() { LC_ALL=C awk -v a="$1" -v b="${2-}" '$0 == a && b == "" { found = 1 } prev == a && $0 == b { found = 1 } { prev = $0 } END { exit !found }' "$STUB/log"; }
t() { called run && flags --rm && flags --network none && flags --pull never && flags --read-only; }
expect "peek: the container is removed afterwards, has no network, and pulls nothing" t

ledger "$(entry database wordpress_test disposable), $(entry database tests-wordpress disposable)"
run peek --known "$W/known.json" "$ANON2"
t() { status 0 && out_has 'every database is recorded disposable'; }
expect "peek: databases that are all recorded disposable say so" t
ledger "$(entry database wordpress_test disposable), $(entry database tests-wordpress keep)"
run peek --known "$W/known.json" "$ANON2"
t() { status 0 && out_has 'holds a database recorded keep: tests-wordpress'; }
expect "peek: one database recorded keep is named" t

# A top level with more entries than peek lists: what was not listed is not known to be absent.
printf '0\td\t1760000000\tmysql\n0\tf\t1760000000\tauto.cnf\n0\ttruncated\t322\n0\tend\n' >"$STUB/run.out"
run peek --known "$NOLEDGER" "$ANON2"
t() { status 0 && out_line "$(printf 'peek\t%s\tmysql\tdatabases=-\tnewest=2025-10-09\tnot judged; only the first 300 of 322 entries were read, and more databases may be among the rest' "$ANON2")"; }
expect "peek: a listing that was cut is not called a data directory without databases" t
printf '0\td\t1760000000\twordpress_test\n0\tf\t1760000000\tauto.cnf\n0\ttruncated\t322\n0\tend\n' >"$STUB/run.out"
ledger "$(entry database wordpress_test disposable)"
run peek --known "$W/known.json" "$ANON2"
t() { status 0 && out_has 'databases=wordpress_test' && out_has 'not judged; only the first 300 of 322 entries were read' && ! out_has 'every database is recorded disposable'; }
expect "peek: nor are its databases called all disposable" t
printf '0\tf\t1760000000\tbinlog.000001\n0\ttruncated\t322\n0\tend\n' >"$STUB/run.out"
run peek --known "$NOLEDGER" "$ANON2"
t() { status 0 && out_line "$(printf 'peek\t%s\tfiles\tentries=322\tnewest=2025-10-09\tbinlog.000001; only the first 300 of 322 entries were read, and a database may be among the rest' "$ANON2")"; }
expect "peek: a cut listing of files says that a database may be among the rest" t
printf '0\td\t1760000000\twordpress_test\n0\tf\t1760000000\tauto.cnf\n0\tend\n1\td\t1760000000\twordpress_test\n1\tf\t1760000000\tauto.cnf\n1\ttruncated\t322\n1\tend\n' >"$STUB/run.out"
ledger "$(entry database wordpress_test disposable)"
run peek --known "$W/known.json" "$ANON1" "$ANON2"
t() { status 0 && out_line "$(printf 'peek\t%s\tmysql\tdatabases=wordpress_test\tnewest=2025-10-09\tevery database is recorded disposable' "$ANON1")" && out_line "$(printf 'peek\t%s\tmysql\tdatabases=wordpress_test\tnewest=2025-10-09\tnot judged; only the first 300 of 322 entries were read, and more databases may be among the rest' "$ANON2")"; }
expect "peek: of two volumes, the one whose listing was cut is the one not judged" t
printf '0\td\t1760000000\twordpress_test\n0\td\t1760000000\tclient_orders\n0\tf\t1760000000\tauto.cnf\n0\ttruncated\t322\n0\tend\n' >"$STUB/run.out"
run peek --known "$W/known.json" "$ANON2"
t() { status 0 && out_has "$(printf '\tnot recorded: client_orders; only the first 300 of 322 entries were read, and more databases may be among the rest')"; }
expect "peek: a cut listing with a database that is not recorded says both" t
ledger "$(entry database wordpress_test disposable), $(entry database client_orders keep)"
run peek --known "$W/known.json" "$ANON2"
t() { status 0 && out_has "$(printf '\tholds a database recorded keep: client_orders; only the first 300 of 322 entries were read, and more databases may be among the rest')"; }
expect "peek: and so does one with a database recorded keep" t

# The script peek runs in the container, run here by sh on three directories: 301 entries (one over the limit), 1, and 300.
mkdir -p "$W/v/0/wordpress_test" "$W/v/1" "$W/v/2"
for ((i = 1; i <= 300; i++)); do : >"$W/v/0/binlog.$i"; : >"$W/v/2/binlog.$i"; done
: >"$W/v/1/only"
PEEKED="$("$PYTHON" -B -c 'import importlib.util, sys
spec = importlib.util.spec_from_file_location("inventory", sys.argv[1])
module = importlib.util.module_from_spec(spec)
spec.loader.exec_module(module)
sys.stdout.write(module.PEEK_SCRIPT.replace("/v/*/", sys.argv[2] + "/*/"))' "$SCRIPT" "$W/v" | sh 2>&1)"
peeked() { LC_ALL=C grep -qxE -- "$1" <<<"$PEEKED"; }
listed() { LC_ALL=C grep -cE "$(printf '^%s\t[df]\t[0-9]+\t' "$1")" <<<"$PEEKED"; }
t() { [ "$(listed 0)" -eq 300 ] && peeked "$(printf '0\ttruncated\t301')" && peeked "$(printf '0\tend')"; }
expect "peek: the script lists the first 300 of 301 entries, and says how many there are" t
t() { peeked "$(printf '1\tf\t[0-9]+\tonly')" && peeked "$(printf '1\tend')" && ! LC_ALL=C grep -q "$(printf '^1\ttruncated')" <<<"$PEEKED"; }
expect "peek: the script does not call a short listing cut" t
t() { [ "$(listed 2)" -eq 300 ] && peeked "$(printf '2\tend')" && ! LC_ALL=C grep -q "$(printf '^2\ttruncated')" <<<"$PEEKED"; }
expect "peek: nor a listing of exactly 300 entries" t

: >"$STUB/log"
run peek --known "$NOLEDGER" "$ANON2" no-such-volume
t() { failed 'no-such-volume: no such volume (docker would create it)' && ! called run; }
expect "peek: a volume that does not exist is refused before docker run" t
: >"$STUB/log"
run peek --known "$NOLEDGER" "$W/dev"
t() { failed "$W/dev: not a volume name (a path would be mounted from this computer)" && [ ! -s "$STUB/log" ]; }
expect "peek: a path is refused before docker is asked" t
: >"$STUB/local-images"
: >"$STUB/log"
run peek --known "$NOLEDGER" "$ANON2"
t() { failed 'neither busybox:latest nor alpine:latest is here to look with, and nothing is pulled' && ! called run; }
expect "peek: without a local image, nothing is pulled" t
run peek --known "$NOLEDGER" --image mine:1 "$ANON2"
expect "peek: an image that is not here is refused" failed 'mine:1: no such local image, and nothing is pulled'
echo 'busybox:latest' >"$STUB/local-images"
printf '0\tunreadable\n' >"$STUB/run.out"
run peek --known "$NOLEDGER" "$ANON2"
expect "peek: a volume that cannot be read is not called empty" failed "$ANON2: cannot be read"
: >"$STUB/run.out"
run peek --known "$NOLEDGER" "$ANON2"
expect "peek: no answer for a volume is not called empty" failed "$ANON2: the container gave no answer for it"

# ---- record ----------------------------------------------------------------------
DEFAULT="$HOME/.config/docker-cleanup/known.json"
run record project shop keep --note 'the client site'
t() { status 0 && out_line "$(printf 'recorded\tproject\tshop\tkeep\t%s' "$DEFAULT")" && [ -f "$DEFAULT" ]; }
expect "record: the ledger is made in its default place" t
run all --root "$W/dev" --show-keep
expect "record: the default ledger is read without --known" row keep volume shop_database 'recorded keep: the client site'
cp "$DEFAULT" "$W/known.before"
run record project shop disposable --note 'a mistake'
t() { failed 'project shop is recorded keep (the client site). Pass --replace to change the verdict' && cmp -s "$DEFAULT" "$W/known.before"; }
expect "record: a verdict is not changed without --replace, and the file stays as it was" t
run record project shop keep --note 'the client site, live orders'
run all --root "$W/dev" --show-keep
expect "record: the same verdict again renews the note" row keep volume shop_database 'recorded keep: the client site, live orders'
run record project shop disposable --note 'the site moved away' --replace
run all --root "$W/dev"
t() { status 0 && row disposable volume shop_database 'recorded disposable: the site moved away' && [ "$(LC_ALL=C grep -c '"name": "shop"' "$DEFAULT")" -eq 1 ]; }
expect "record: --replace changes the verdict, in one entry" t
run record --known "$W/known-env.json" volume "$ANON2" disposable --note 'an id'
t() { failed "volume $ANON2: an id is not a stable name" && [ ! -e "$W/known-env.json" ]; }
expect "record: an anonymous volume's id is refused, and no file is made" t
run record database wordpress_test disposable --note ' '
expect "record: an empty note is refused" failed 'database wordpress_test: note is required: say what it is'
run record --known "$W/known-env.json" volume scratch-data keep --note "$(printf 'one line\nanother')"
t() { failed 'volume scratch-data: note must be one line, without tabs or other control characters' && [ ! -e "$W/known-env.json" ]; }
expect "record: a note of two lines, which would break a row in two, is refused" t
run record --known "$W/known-env.json" volume scratch-data keep --note "$(printf 'ok\tvolume\tanother\tinjected')"
expect "record: a note with a tab, which would add cells to a row, is refused" t
run record --known "$W/known-env.json" project "$GDIR" keep --note 'the environment of the worktree'
t() { failed "project $GDIR: not a name Docker Compose gives a project (lower case letters, digits, - and _). The owner column has the name to record: $G" && [ ! -e "$W/known-env.json" ]; }
expect "record: a project name that no project can have is refused, with the name to record" t
run record --known "$W/known-env.json" project shop.v2 keep --note 'a dot'
t() { failed 'project shop.v2: not a name Docker Compose gives a project (lower case letters, digits, - and _). The owner column has the name to record: shopv2' && [ ! -e "$W/known-env.json" ]; }
expect "record: a project name with a dot is refused" t
run record --known "$W/known-env.json" project Shop keep --note 'an upper case letter'
t() { failed 'project Shop: not a name Docker Compose gives a project (lower case letters, digits, - and _). The owner column has the name to record: shop' && [ ! -e "$W/known-env.json" ]; }
expect "record: and so is one with an upper case letter" t
DOCKER_CLEANUP_KNOWN="$W/known-env.json" run record database wordpress_test disposable --note 'the PHPUnit database'
t() { status 0 && [ -f "$W/known-env.json" ] && LC_ALL=C grep -qF '"name": "wordpress_test"' "$W/known-env.json"; }
expect "record: DOCKER_CLEANUP_KNOWN names the ledger" t

# Two records at once. Without the lock both read the same entries, and the one that replaces
# the file last drops what the other added, while both say "recorded".
# running PID: that process is still there, and is not a zombie.
running() { case "$(ps -o stat= -p "$1" 2>/dev/null)" in '' | Z*) return 1 ;; esac; }
has_entry() { LC_ALL=C grep -qF -- "\"name\": \"$1\"" "$LOCKED"; }
# verdicts_of NAME: the verdict of every entry of that name in the ledger, one a line.
verdicts_of() { "$PYTHON" -c 'import json, sys
for entry in json.load(open(sys.argv[1], encoding="utf-8"))["entries"]:
    if entry["name"] == sys.argv[2]:
        print(entry["verdict"])' "$LOCKED" "$1"; }
LOCKED="$W/known-locked.json"
run record --known "$LOCKED" volume first keep --note 'before the others'
rm -f "$W/held" "$W/go"
# Stands for another record: takes the lock that record takes, says so by making $W/held, and once
# $W/go is there adds two entries to the ledger and lets go of the lock. It waits a minute at most, so
# that nothing is left running when the test is stopped halfway.
"$PYTHON" -B - "$LOCKED.lock" "$W/held" "$W/go" "$LOCKED" <<'HOLDER' &
import fcntl
import json
import os
import sys
import time

lock, held, go, ledger = sys.argv[1:5]
handle = os.open(lock, os.O_RDWR | os.O_CREAT, 0o600)
fcntl.flock(handle, fcntl.LOCK_EX)
open(held, 'w').close()
deadline = time.time() + 60
while not os.path.exists(go) and time.time() < deadline:
    time.sleep(0.05)
with open(ledger, encoding='utf-8') as source:
    data = json.load(source)
data['entries'].append({'kind': 'volume', 'name': 'meanwhile', 'verdict': 'keep', 'note': 'by the other record'})
data['entries'].append({'kind': 'volume', 'name': 'third', 'verdict': 'disposable', 'note': 'by the other record'})
with open(ledger + '.new', 'w', encoding='utf-8') as out:
    json.dump(data, out, indent='\t')
os.replace(ledger + '.new', ledger)
os.close(handle)
HOLDER
HOLDER=$!
for _ in $(seq 1 100); do
	[ -e "$W/held" ] && break
	sleep 0.1
done
"$PYTHON" -B "$SCRIPT" record --known "$LOCKED" volume second keep --note 'while the lock is held' >"$W/out" 2>"$W/err" &
RECORD=$!
"$PYTHON" -B "$SCRIPT" record --known "$LOCKED" volume third keep --note 'the other record says otherwise' >"$W/out3" 2>"$W/err3" &
RECORD3=$!
sleep 1
t() { [ -e "$W/held" ] && running "$RECORD" && running "$RECORD3" && has_entry first && ! has_entry second && ! has_entry third; }
expect "record: waits while another record holds the lock of the ledger" t
: >"$W/go"
wait "$HOLDER"
wait "$RECORD"
RC=$?
OUT="$(cat "$W/out")"
ERR="$(cat "$W/err")"
t() { status 0 && out_line "$(printf 'recorded\tvolume\tsecond\tkeep\t%s' "$LOCKED")" && has_entry first && has_entry meanwhile && has_entry second; }
expect "record: reads the ledger again once it has the lock, so what the other record added stays" t
# A ledger named through a link: the entries are in the file the link leads to.
mkdir -p "$W/shared" && printf '{"entries": []}\n' >"$W/shared/ledger.json" && ln -s "$W/shared/ledger.json" "$W/ledger-by-link.json"
run record --known "$W/ledger-by-link.json" project important keep --note 'named through a link'
t() { status 0 && out_line "$(printf 'recorded\tproject\timportant\tkeep\t%s' "$W/ledger-by-link.json")" && [ -L "$W/ledger-by-link.json" ] && LC_ALL=C grep -q '"important"' "$W/shared/ledger.json" && [ -e "$W/shared/ledger.json.lock" ] && [ ! -e "$W/ledger-by-link.json.lock" ]; }
expect "record: a ledger named through a link is written where the link leads, with the lock beside it, and the link stays" t
wait "$RECORD3"
RC=$?
OUT="$(cat "$W/out3")"
ERR="$(cat "$W/err3")"
t() { failed 'volume third is recorded disposable (by the other record). Pass --replace to change the verdict' && [ "$(verdicts_of third)" = disposable ]; }
expect "record: checks the verdict against what the ledger holds once it has the lock" t
# The lock is held until the ledger is replaced: a record that is stopped right before it replaces
# the file keeps the next one waiting. The first record runs with an os.replace that makes
# $W/at-replace and then waits for $W/go. A ledger of its own: this scene does not lean on the last one.
LOCKED="$W/known-slow.json"
run record --known "$LOCKED" volume first keep --note 'before the others'
rm -f "$W/at-replace" "$W/go"
"$PYTHON" -B - "$SCRIPT" "$W/at-replace" "$W/go" record --known "$LOCKED" volume slow keep --note 'stopped before it replaces the file' >"$W/out" 2>"$W/err" <<'SLOW' &
import importlib.util
import os
import sys
import time

script, at_replace, go = sys.argv[1:4]
spec = importlib.util.spec_from_file_location('inventory', script)
inventory = importlib.util.module_from_spec(spec)
spec.loader.exec_module(inventory)
replace = os.replace


def slow(source, target):
    open(at_replace, 'w').close()
    deadline = time.time() + 60  # as above: not for ever
    while not os.path.exists(go) and time.time() < deadline:
        time.sleep(0.05)
    replace(source, target)


os.replace = slow
sys.exit(inventory.main(sys.argv[4:]))
SLOW
SLOW=$!
for _ in $(seq 1 100); do
	[ -e "$W/at-replace" ] && break
	sleep 0.1
done
"$PYTHON" -B "$SCRIPT" record --known "$LOCKED" volume fast keep --note 'has to wait' >"$W/out4" 2>"$W/err4" &
FAST=$!
sleep 1
t() { [ -e "$W/at-replace" ] && running "$SLOW" && running "$FAST" && has_entry first && ! has_entry slow && ! has_entry fast; }
expect "record: holds the lock until it has replaced the ledger" t
: >"$W/go"
wait "$SLOW"
RC=$?
OUT="$(cat "$W/out")"
ERR="$(cat "$W/err")"
t() { status 0 && out_line "$(printf 'recorded\tvolume\tslow\tkeep\t%s' "$LOCKED")"; }
expect "record: the record that was stopped goes on to replace the ledger" t
wait "$FAST"
RC=$?
OUT="$(cat "$W/out4")"
ERR="$(cat "$W/err4")"
t() { status 0 && has_entry first && has_entry slow && has_entry fast; }
expect "record: and the one that waited adds its entry to what that record wrote" t
MANY="$W/known-many.json"
PIDS=()
for I in 1 2 3 4 5 6 7 8; do
	"$PYTHON" -B "$SCRIPT" record --known "$MANY" volume "at-once-$I" keep --note "number $I" >/dev/null 2>"$W/err-$I" &
	PIDS+=("$!")
done
REFUSED=0
for P in "${PIDS[@]}"; do wait "$P" || REFUSED=$((REFUSED + 1)); done
RC=$REFUSED
OUT="$(cat "$MANY")"
ERR="$(cat "$W"/err-[1-8])"
t() { status 0 && [ "$(LC_ALL=C grep -c '"name": "at-once-' <<<"$OUT")" -eq 8 ]; }
expect "record: eight records at once all reach the ledger" t

run nonsense
t() { status 2 && [ -z "$OUT" ]; }
expect "an unknown command is a usage error" t

echo
echo "passed: $PASS, failed: $FAIL"
[ "$FAIL" -eq 0 ]
