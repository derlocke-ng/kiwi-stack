import json
from pathlib import Path
import re
import subprocess
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[1]
USAGE = (ROOT / 'docs/usage.md').read_text().replace(r'\|', '|')
REFERENCE = (ROOT / 'docs/reference.md').read_text()
APPLY = (ROOT / 'docs/apply.md').read_text()


class Usage(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.home = Path(tmp.name)
        # Even the commands that run before stack.env have to use files of their own.
        for name in ('kiwi-stack', 'lib.sh'):
            script = (ROOT / name).read_text()
            for folder in ('/etc/', '/var/lib/', '/usr/local/', '/run/'):
                script = script.replace(folder, str(self.home) + folder)
            (self.home / name).write_text(script)
        (self.home / 'kiwi-stack').chmod(0o755)
        self.settings = self.home / 'etc/kiwi-server/stack.env'
        self.settings.parent.mkdir(parents=True)
        self.env = dict(PATH=f'{self.home}:/usr/bin:/bin', KIWI_STACK_LIB=str(self.home / 'lib.sh'))
        for command in ('systemctl', 'logger', 'podman', 'docker', 'networkctl', 'nmcli', 'ping', 'ip', 'curl'):
            self.stub(command, 'exit 1')

    def stub(self, name, script):
        path = self.home / name
        path.write_text('#!/bin/bash\n' + script)
        path.chmod(0o755)

    def shell(self, script, rc=0):
        result = subprocess.run(['bash', '-euo', 'pipefail', '-c', script], cwd=self.home, env=self.env,
                                text=True, capture_output=True, timeout=10)
        if rc is None:
            return result.returncode
        self.assertEqual(result.returncode, rc, result.stdout + result.stderr)
        return result.stdout + result.stderr

    def stack(self, runtime, extra=''):
        self.settings.write_text(f'STACK_RUNTIME={runtime}\nSTACK_DIR={self.home}\nSTACK_PREFIX=kn\n'
                                 'STACK_SERVICES="kn-app"\nSTACK_UNITS=""\n' + extra)

    def test_commands(self):
        documented = set(re.findall(r'^\| `kiwi-stack ([a-z-]+)', USAGE, re.M))
        for runtime in ('podman', 'docker'):
            self.stack(runtime, 'STACK_READY=kn-spare\nSTACK_LEASED=kn-app\n')
            usage = self.shell('./kiwi-stack unknown', 1).split('kiwi-stack ', 1)[1]
            commands = {part.split()[0] for part in re.sub(r'\[.*?\]', '', usage).split('|')}
            with self.subTest(runtime=runtime):
                self.assertFalse({'lease', 'leave', 'stay', 'address', 'up', 'cache-near', 'cache-watch', 'when-mounted'} - commands)
                self.assertEqual(commands, documented)
                self.stub('systemctl' if runtime == 'podman' else 'docker', 'echo running')
                for verb, name in [('ready', 'kn-spare'), ('lease', 'kn-app')]:
                    result = self.shell(f'./kiwi-stack {verb}')
                    self.assertEqual(result.split()[0], name)
                    if 'command not found' in result:
                        self.assertIn(result.strip().split(': ', 2)[-1], USAGE.split('`'))
                    else:
                        self.assertEqual(result.split(), [name, 'running'])

    def test_arguments(self):
        self.stack('podman', 'STACK_READY=kn-spare\nSTACK_LEASED=kn-app\n')
        rows = re.findall(r'^\| `kiwi-stack (.*?)` \|', USAGE, re.M)
        for args, rc in [('mounted', 2), ('ready bad', 1), ('lease bad', 1), ('wg-key', 1), ('update --forget', 1)]:
            with self.subTest(args=args):
                usage = self.shell('./kiwi-stack ' + args, rc).strip().split('kiwi-stack ')[1]
                if args == 'wg-key':
                    self.assertEqual(set(usage.split(' ', 1)[1].split('|')),
                                     {r.split(' ', 1)[1] for r in rows if r.startswith('wg-key ')})
                elif args.startswith('update'):
                    for option in re.findall(r'--[a-z-]+ NAME', usage):
                        self.assertIn('update ' + option, rows)
                else:
                    self.assertIn(usage, rows)

    def test_wg_arguments(self):
        self.stack('podman')
        for args in ('fill', 'trial', 'trial dest'):
            with self.subTest(args=args):
                result = self.shell('./kiwi-stack wg-key ' + args, 1)
                self.assertIn('usage: kiwi-stack wg-key ', result)
                self.assertNotIn('unbound variable', result)

    def test_address(self):
        self.stub('ip', '''case "$*" in
          *route*) echo "default via 192.168.1.1 dev eth0" ;;
          *addr*) echo "2: eth0 inet 192.168.1.30/24" ;;
          neigh*) echo "192.168.1.1 lladdr aa:bb:cc:dd:ee:ff" ;;
        esac''')
        (self.home / 'etc/systemd/network').mkdir(parents=True)
        self.stub('networkctl', 'echo "(configured)"')
        row = next(line for line in USAGE.splitlines() if line.startswith('| `kiwi-stack address ADDRESS'))
        managers = re.findall(r'systemd-networkd|NetworkManager', self.shell('./kiwi-stack address', 3))
        self.stub('nmcli', 'echo "$*" >> calls; echo kiwi-static')
        for manager in managers:
            self.stub('systemctl', f'[[ "$*" == *{manager}* ]]')
            self.shell('./kiwi-stack address 192.168.1.30/24 192.168.1.1 1.1.1.1')
            self.assertEqual(self.shell('./kiwi-stack address'), 'eth0 192.168.1.30/24 fixed\n')
            if manager == 'NetworkManager':
                self.assertIn('connection modify kiwi-static ipv4.method manual', (self.home / 'calls').read_text())
            else:
                self.assertIn('DNS=1.1.1.1', (self.home / 'etc/systemd/network/05-kiwi-lan.network').read_text())
        self.assertEqual(set(managers), set(re.findall(r'systemd-networkd|NetworkManager', row)))
        self.assertIn('address [ADDRESS/PREFIX GATEWAY [DNS...]]', self.shell('./kiwi-stack address bad', 1))

    def test_reference(self):
        bundle = """KS_VERSION=1 KS_ROLE=master KS_STACK_USER=app KS_STACK_PREFIX=kn KS_STACK_RUNTIME=podman
KS_STACK_DIR=$PWD/stack KS_STACK_SERVICES=(kn-app) KS_STACK_READY=(kn-spare) KS_STACK_LEASED=(kn-app)
KS_STACK_MODULES=(app) KS_STACK_FILES=(names:0644) KS_STACK_LIVE=(names) KS_STACK_DIRS=() KS_STACK_UNITS=() KS_STACK_QUADLETS=()
KS_STACK_APPS=('app|kn-app|names|') KS_STACK_NAMES_VIEW='master kiwi' KS_STACK_NAMES_ASK='home - 10.0.0.1'
KS_STACK_VPN_CONTAINER=kn-vpn-client KS_STACK_MESH_SUBNET='' KS_STACK_MESH_VIA='' KS_STACK_NTP=(10.0.0.1)
KS_ROLE_WEEKLY_UPDATE='Sun *-*-* 02:00' KS_ROLE_DAILY_VPN_RESTART=05:00 KS_ROLE_APT_PROXY=http://cache.home:3142
KS_ROLE_CACHE_AT=('cache.home 192.168.1.2')
declare -A KS_ROLE_REGISTRY_MIRRORS=([docker.io]=cache.home/docker.io)
"""
        (self.home / 'stack.sh').write_text(bundle)
        self.shell('''
            . ./lib.sh
            ks_bundle_known stack.sh
            . ./stack.sh
            KS_BUNDLE_DIR=$PWD KS_STACK_SELF=$PWD/kiwi-stack KS_OS=debian
            chown() { :; }
            systemctl() { [[ $1 != is-failed ]]; }
            ks_retire_docker() { :; }
            echo home > names
            ks_stack_unpack
            [[ ${KS_LIVE_CHANGED[0]} == "$KS_STACK_DIR/names" ]]
            mkdir -p stack/kn-vpn-client
            echo "Endpoint = kiwi.home:1234" > stack/kn-vpn-client/wg0.conf
            KS_CHANGED=("$KS_SYSTEMD_DIR/part.service")
            ks_stack_note_pending
            ks_stack_units
            ks_wg_install
            ks_local_cache
            ./kiwi-stack cache-near
            touch etc/chrony.conf
            ks_time_servers
            grep -q 'server 10.0.0.1 iburst prefer' etc/chrony.conf
        ''')
        settings = set(re.findall(r'^(STACK_\w+)=', self.settings.read_text(), re.M))
        with self.subTest('stack.env'):
            self.assertEqual(settings, set(re.findall(r'`(STACK_\w+)`', REFERENCE)))
        with self.subTest('bundle'):
            self.assertFalse(set(re.findall(r'(KS_\w+)=', bundle)) - set(re.findall(r'`(KS_\w+)', REFERENCE)))
        paths = {str(f.relative_to(self.home)) for d in ('etc', 'var', 'usr') for f in (self.home / d).rglob('*') if f.is_file()}
        with self.subTest('files and units'):
            listed = set(REFERENCE.split('`')[1::2])
            self.assertFalse({p for p in paths if '/' + p not in listed and Path(p).name not in listed})

    def test_verify(self):
        self.stack('docker', 'STACK_SERVICES="kn-app kn-game kn-tang-home"\nSTACK_LEASED=kn-app\n')
        self.shell('mkdir -p run/kiwi-stack/sleeping etc/kiwi/rings-stopped; touch run/kiwi-stack/sleeping/kn-game etc/kiwi/rings-stopped/home')
        self.assertIn('asleep', self.shell('KS_VERIFY_TRIES=1 ./kiwi-stack verify'))
        self.assertIn('still runs', self.shell('echo $$ > run/kiwi-stack/restoring; KS_RESTORE_WAIT=0 ./kiwi-stack verify'))
        marks = {p for p in REFERENCE.split('`')[1::2] if p.startswith('/') and (self.home / p[1:]).exists()}
        self.assertFalse({'/run/kiwi-stack/sleeping', '/etc/kiwi/rings-stopped', '/run/kiwi-stack/restoring'} - marks)

    def test_endpoint(self):
        self.stack('podman', 'STACK_VPN_CONTAINER=kn-vpn-client\n')
        self.stub('logger', ':')
        self.stub('systemctl', 'echo "$*" >> calls')
        folder = self.home / 'kn-vpn-client'
        folder.mkdir()
        (folder / 'wg0.conf').write_text('Endpoint = 192.0.2.1:51820\n')
        (folder / 'wg0.resolved.conf').write_text('Endpoint = 192.0.2.2:51820\n')
        self.shell('./kiwi-stack endpoint')
        self.assertEqual((folder / 'wg0.resolved.conf').read_text(), (folder / 'wg0.conf').read_text())
        self.assertIn('restart kn-vpn-client.service', (self.home / 'calls').read_text())
        row = next(line for line in USAGE.splitlines() if line.startswith('| `kiwi-stack endpoint'))
        service = (self.home / 'calls').read_text().splitlines()[0].split()[-1]
        self.assertIn(service, row)

    def test_apply_images(self):
        observed = {}
        for mode in ('registry', 'off'):
            self.shell(f'''
                . ./lib.sh
                KS_STACK_IMAGES=(here missing) KS_STACK_RUNTIME=podman KS_STACK_AUTO_UPDATE={mode}
                ks_stack_make_room() {{ :; }}
                podman() {{ [[ $3 == here ]]; }}
                ks_pull_image() {{ echo "$1" >> pulled; }}
                : > pulled
                ks_stack_pull
            ''')
            observed[mode] = (self.home / 'pulled').read_text().split()
        modes = re.findall(r'`KS_STACK_AUTO_UPDATE=(\w+)`', APPLY)
        self.assertEqual([observed[m] for m in modes], [['missing'], ['here', 'missing']])

    def test_apply_waits(self):
        waits = APPLY.split('## An app that waits for its backup')[1].split('## ')[0]
        codes = []
        for disk in ('other', 'app'):
            codes.append(self.shell(f'''. ./lib.sh
                KS_WAITS=('app|failed') KS_WAITS_DISK=" {disk} "
                ks_stack_waits
            ''', rc=None))
        self.assertEqual(codes, [int(n) for n in re.findall(r'exit code (\d+)', waits)])

    def test_held(self):
        self.env["KS_QUADLET_DIR"] = str(self.home)
        (self.home / "kn-app.container").write_text("Image=app:1\n")
        self.stub("podman", '[[ $* == "image exists app:1" ]]')
        for runtime, unit in [('docker', 'kiwi-stack.service'), ('podman', 'kn-app.service')]:
            self.stack(runtime)
            self.stub('systemctl', 'echo "$*" >> calls')
            if runtime == 'docker':
                self.shell('touch etc/kiwi-server/whole-pending')
            self.shell('echo kn-app > etc/kiwi-server/restart-pending; ./kiwi-stack held')
            self.assertFalse((self.settings.parent / 'whole-pending').exists())
            self.assertFalse((self.settings.parent / 'restart-pending').exists())
            self.assertIn('restart ' + unit, (self.home / 'calls').read_text())
        restarted = (self.home / 'calls').read_text().splitlines()
        row = next(line for line in USAGE.splitlines() if line.startswith('| `kiwi-stack held'))
        self.assertIn(restarted[0].split()[-1], row.split('`'))

    def test_docker_held(self):
        self.stack('docker', 'STACK_SERVICES="kn-app kn-db kn-web"\n')
        self.stub('systemctl', 'if [[ $1 == restart ]]; then echo "$*" >> calls; fi')
        self.stub('docker', '''
            case "$*" in
                *HostConfig.NetworkMode*) echo "${!#}$(cat "${!#}" 2>/dev/null) bridge true" ;;
                "compose "*" up "*) echo up >> calls; echo new > kn-db ;;
                "restart "*) echo "$*" >> calls; [[ ! -f refuse ]] ;;
            esac
        ''')
        self.shell('''
            mkdir -p usr/local/bin
            ln -s "$PWD/kiwi-stack" usr/local/bin/kiwi-stack
            touch docker-compose.yml refuse
            printf '%s\n' kn-app kn-db > etc/kiwi-server/restart-pending
            ./kiwi-stack held
        ''', 1)
        pending = self.settings.parent / 'restart-pending'
        self.assertTrue(pending.exists())
        self.assertEqual((self.home / 'calls').read_text().splitlines(), ['up', 'restart kn-app'])
        self.shell('rm refuse kn-db; ./kiwi-stack held')
        self.assertFalse(pending.exists())
        self.assertEqual((self.home / 'calls').read_text().splitlines(), ['up', 'restart kn-app'] * 2)

    def test_install(self):
        self.env.update(KIWI_PREFIX=str(self.home / 'prefix'), INSTALLER=str(ROOT / 'install.sh'))
        uninstall = (ROOT / 'docs/install.md').read_text().split('## Uninstall')[1]
        for option in ('', '--purge'):
            self.shell('"$INSTALLER" install; touch prefix/lib/kiwi-stack/{wg-key,names-upstream}.sh')
            helpers = {p.name for p in (self.home / 'prefix/lib/kiwi-stack').glob('*.sh') if p.name != 'lib.sh'}
            self.shell(f'"$INSTALLER" uninstall {option}')
            self.assertFalse(any(p.is_file() for p in (self.home / 'prefix').rglob('*')))
        self.assertEqual(helpers, set(re.findall(r'`([\w-]+\.sh)`', uninstall)))

    def test_preflight(self):
        self.stub('podman', 'if [[ $1 == run ]]; then exit "$CHECK"; fi')
        self.shell('mkdir quadlets; echo Image=app > quadlets/kn-app.container')
        warned = []
        for rc in (1, 123, 124, 125, 126, 127, 128):
            self.env['CHECK'] = str(rc)
            result = self.shell('''
                . ./lib.sh
                KS_STACK_DIR=$PWD/stack KS_BUNDLE_DIR=$PWD KS_PREFLIGHT_DIR=$PWD
                if ! ks_preflight_one kn-app check; then echo refused; fi
            ''')
            if 'warning:' in result:
                warned.append(rc)
            else:
                self.assertIn('refused', result)
        row = next(line for line in REFERENCE.splitlines() if line.startswith('| `KS_STACK_CHECKS`'))
        self.assertEqual(re.findall(r'(\d+) to (\d+)', row), [(str(min(warned)), str(max(warned)))])
        self.assertEqual(warned, list(range(min(warned), max(warned) + 1)))

    def test_docker_mirrors(self):
        self.stack('docker')
        self.stub('systemctl', 'echo "$*" >> calls; [[ ! -e refuse ]]')
        self.stub('dockerd', '[[ $1 == --validate && ! -e invalid ]]')
        self.stub('ip', 'echo "default via 192.168.1.1 dev eth0"')
        self.stub('curl', '''
            [[ -f near ]] || exit 7
            case "$*" in
                */lan) echo 192.168.1.2 ;;
                *"cache.home:443:192.168.1.2"*) echo 200 ;;
            esac
        ''')
        self.shell('''
            mkdir -p usr/local/bin run
            ln -s "$PWD/kiwi-stack" usr/local/bin/kiwi-stack
            touch etc/hosts near
        ''')
        apply = '''
            . ./lib.sh
            chown() { :; }
            KS_STACK_RUNTIME=docker
            declare -A KS_ROLE_REGISTRY_MIRRORS=([docker.io]="cache.home mirror.home:5000" [quay.io]=other.home)
            ks_local_cache
            ks_cache_near
        '''
        daemon = self.home / 'etc/docker/daemon.json'
        calls = self.home / 'calls'
        self.shell(apply)
        self.assertEqual(json.loads(daemon.read_text()), {'registry-mirrors': ['https://cache.home', 'https://mirror.home:5000']})
        self.shell(apply)
        self.assertEqual(calls.read_text().splitlines(), ['reload docker.service'])
        self.stub('docker', 'if [[ $1 == compose && $4 == pull ]]; then echo pull >> calls; fi')
        self.shell('rm near; ./kiwi-stack update')
        self.assertEqual(json.loads(daemon.read_text()), {'registry-mirrors': ['https://mirror.home:5000']})
        self.assertEqual(calls.read_text().splitlines(), ['reload docker.service'] * 2 + ['pull'])
        self.shell(apply.replace('cache.home mirror.home:5000', ''))
        self.assertFalse(daemon.exists())
        self.assertEqual(calls.read_text().splitlines()[-1], 'reload docker.service')
        result = self.shell(apply.replace('cache.home mirror.home:5000', 'cache.home/docker.io'))
        self.assertIn('cache.home/docker.io', result)
        self.assertFalse(daemon.exists())

        # No marker, a link, and an edit after we wrote the file are all someone else's.
        calls.write_text('')
        daemon.write_text('{"debug":true}\n')
        self.assertIn('daemon.json', self.shell(apply))
        self.assertEqual(daemon.read_text(), '{"debug":true}\n')
        daemon.unlink()
        daemon.symlink_to('absent')
        self.assertIn('daemon.json', self.shell(apply))
        self.assertTrue(daemon.is_symlink())
        daemon.unlink()
        self.assertIn('daemon.json', self.shell('touch invalid; ' + apply))
        self.assertFalse(daemon.exists())
        self.assertEqual(calls.read_text(), '')
        self.assertIn('reload', self.shell('rm invalid; touch refuse; ' + apply))
        self.assertFalse(daemon.exists())
        self.shell('rm refuse; ' + apply)
        previous = daemon.read_bytes()
        self.assertIn('reload', self.shell('touch refuse near; ./kiwi-stack cache-near'))
        self.assertEqual(daemon.read_bytes(), previous)
        daemon.write_text('{"debug":false}\n')
        self.assertIn('daemon.json', self.shell('touch near; ./kiwi-stack cache-near'))
        self.assertEqual(daemon.read_text(), '{"debug":false}\n')
        self.assertEqual(calls.read_text().splitlines(), ['reload docker.service'] * 3)

    def test_docker_preflight(self):
        self.stub('docker', '''
            if [[ $1 == image ]]; then [[ $* == "image inspect nginx:1" && ! -e missing ]]; exit; fi
            echo "$*" >> calls
            for arg; do
                if [[ $arg == */new/kn-nginx/nginx.conf:*/nginx.conf:ro ]]; then
                    cat "${arg%%:*}" >> calls
                    grep -q bad "${arg%%:*}" && { echo "nginx: unknown directive"; exit 1; }
                fi
            done
        ''')
        self.shell('''
            mkdir -p stack/kn-nginx/acme bundle/kn-nginx run
            echo good > stack/kn-nginx/nginx.conf
            echo bad > bundle/kn-nginx/nginx.conf
            cat > bundle/docker-compose.yml <<EOF
services:
  kn-nginx:
    image: "nginx:1"
    volumes:
    - "./kn-nginx/nginx.conf:/etc/nginx/nginx.conf:ro"
    - $PWD/stack/kn-nginx/acme:/acme:z
    - $PWD/stack/kn-nginx/log:/var/log/nginx:z
    - data:/data
    extra_hosts:
    - "app.home:10.1.0.5"
  kn-app:
    image: other
EOF
            cp bundle/docker-compose.yml stack/
        ''')
        check = '''
            . ./lib.sh
            KS_STACK_RUNTIME=docker KS_STACK_DIR=$PWD/stack KS_BUNDLE_DIR=$PWD/bundle KS_PREFLIGHT_DIR=$PWD/run
            KS_STACK_CHECKS=("kn-nginx|nginx -t")
            ks_stack_preflight
        '''
        calls = self.home / 'calls'
        self.shell('KS_NO_PREFLIGHT=1; ' + check)
        self.shell('touch missing; ' + check)
        self.assertFalse(calls.exists())
        result = self.shell('rm missing; ' + check, 1)
        self.assertIn('nginx: unknown directive', result)
        self.assertIn('kn-nginx would not start', result)
        self.assertIn('--rm --network none', calls.read_text())
        self.assertIn('/acme:/acme:ro', calls.read_text())
        self.assertIn('--tmpfs /var/log/nginx', calls.read_text())
        self.assertNotIn('data:/data', calls.read_text())
        self.assertIn('--add-host app.home:10.1.0.5 --entrypoint sh nginx:1 -c nginx -t\nbad', calls.read_text())
        self.assertEqual((self.home / 'stack/kn-nginx/nginx.conf').read_text(), 'good\n')
        self.assertFalse(list((self.home / 'run').iterdir()))
        self.shell('echo good > bundle/kn-nginx/nginx.conf; rm calls; ' + check)
        self.assertFalse(calls.exists())
        self.shell('echo better > bundle/kn-nginx/nginx.conf; ' + check)
        self.assertIn('better', calls.read_text())
        self.shell(check.replace('ks_stack_preflight', '''
            KS_FILES[stack/docker-compose.yml]=$(base64 -w0 < bundle/docker-compose.yml)
            KS_FILES[stack/kn-nginx/nginx.conf]=$(echo embedded | base64)
            KS_BUNDLE_DIR= KS_STACK_CHECKS=("kn-nginx|exec nginx -t")
            ks_stack_preflight
        '''))
        self.assertIn('--entrypoint nginx nginx:1 -t\nembedded', calls.read_text())

    def test_update(self):
        self.stack('docker')
        self.stub('docker', 'if [[ "$*" == *"compose "*" pull" ]]; then echo "connection refused"; exit 1; fi; exit 0')
        self.stub('systemd-run', 'echo "$*" > retry')
        self.stub('sleep', 'echo "$1" >> delays')
        result = self.shell('mkdir run; ./kiwi-stack update', 75)
        self.assertIn('update postponed', result)
        self.assertIn('A postponed update exits with 75.', ' '.join(USAGE.split()))
        self.assertIn('--on-active=6h', (self.home / 'retry').read_text())
        delays = (self.home / 'delays').read_text().split()
        self.assertIn(tuple(delays), re.findall(r'(\d+) and then (\d+) seconds', USAGE))
        self.assertTrue((self.home / 'run/kiwi-stack/update-postponed').exists())

    def test_room(self):
        self.stub('podman', 'if [[ $1 == info ]]; then echo "$PWD"; elif [[ $1 == ps ]]; then echo "$USE" >> looked; fi')
        self.stub('df', 'echo "$USE%"')
        self.shell('''. ./lib.sh
            KS_STACK_RUNTIME=podman KS_STACK_IMAGES=(new) KS_STACK_SERVICES=(kn-app)
            for USE in 84 85; do export USE; ks_stack_make_room new; done
        ''')
        threshold, = (self.home / 'looked').read_text().split()
        self.assertIn(threshold, re.findall(r'From (\d+) % full', USAGE))

    def test_mesh_route(self):
        self.stub('ip', 'if [[ $2 == show ]]; then echo "$3 dev podman0"; else echo "$*" >> routes; fi')
        row = next(line for line in USAGE.splitlines() if line.startswith('| `kiwi-stack mesh-route'))
        keys = re.findall(r'`(STACK_\w+)`', row)
        for via in ('10.0.0.1', ''):
            self.stack('podman', 'STACK_MESH_SUBNET=10.1.0.0/16\n' + ''.join(f'{key}={via}\n' for key in keys))
            self.shell('./kiwi-stack mesh-route')
        self.assertEqual((self.home / 'routes').read_text().splitlines(),
                         ['route replace 10.1.0.0/16 via 10.0.0.1', 'route del 10.1.0.0/16 dev podman0'])

    def test_proxy(self):
        self.shell('''
            . ./lib.sh
            KS_STACK_DIR=$PWD KS_STACK_PREFIX=kn KS_STACK_RUNTIME=podman
            mkdir kn-nginx
            echo 'listen 80;' > kn-nginx/nginx.conf
            ks_conf_keep kn-nginx/nginx.conf
            echo 'listen 443;' > kn-nginx/nginx.conf
            ks_stack_reload_due() { echo kn-nginx; }
            ks_proxy_runs() { return 0; }
            ks_proxy_take() { KS_PROXY_SAID="bind() to 0.0.0.0:443 failed"; grep -q '80;' kn-nginx/nginx.conf || return 2; }
            ks_stack_tls_reload
            [[ $KS_PROXY_REFUSED == kn-nginx ]]
        ''')
        self.assertEqual((self.home / 'kn-nginx/nginx.conf').read_text(), 'listen 80;\n')
        saved = self.shell('. ./lib.sh; ks_conf_before').strip()
        self.assertIn(Path(saved).name, APPLY.split('`'))
