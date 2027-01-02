import json
from pathlib import Path
import base64
import re
import shutil
import subprocess
import tempfile
import time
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
        (self.home / 'bash').symlink_to(shutil.which('bash'))
        self.env = dict(PATH=f'{self.home}:/usr/bin:/bin', KIWI_STACK_LIB=str(self.home / 'lib.sh'))
        for command in ('systemctl', 'logger', 'podman', 'docker', 'networkctl', 'nmcli', 'ping', 'ip', 'curl'):
            self.stub(command, 'exit 1')

    def stub(self, name, script):
        path = self.home / name
        path.write_text('#!/usr/bin/env bash\n' + script)
        path.chmod(0o755)

    def shell(self, script, rc=0):
        result = subprocess.run(['bash', '-euo', 'pipefail', '-c', script], cwd=self.home, env=self.env,
                                text=True, capture_output=True, timeout=10, start_new_session=True)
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

    def test_address_and_a_phone(self):
        """A phone on a USB cable is a network card with a default route: it never gets the machine's address (backlog 411)"""
        self.env['KS_SYS_NET'] = str(self.home / 'sys')
        self.stub('ip', '''case "$*" in
          *route*) cat routes ;;
          *addr*) echo "2: eth0 inet 192.168.1.30/24" ;;
          neigh*) echo "192.168.1.1 lladdr aa:bb:cc:dd:ee:ff" ;;
        esac''')
        self.stub('systemctl', '[[ "$*" == *NetworkManager* ]]')
        self.stub('nmcli', 'echo "$*" >> calls; [[ $* != *match.driver* || ! -e old ]] || exit 2; echo kiwi-static')
        lan, usb = 'default via 192.168.1.1 dev eth0\n', 'default via 192.168.42.129 dev usb0\n'

        def cards(routes, **driver):
            shutil.rmtree(self.home / 'sys', ignore_errors=True)
            for card, name in driver.items():
                (self.home / 'sys' / card / 'device').mkdir(parents=True)
                (self.home / 'sys' / card / 'device/driver').symlink_to('../../../bus/drivers/' + name)
            (self.home / 'routes').write_text(routes)
            (self.home / 'calls').write_text('')

        def matched():
            return re.findall(r'^connection modify kiwi-static match.driver (.*)$', (self.home / 'calls').read_text(), re.M)
        for card, others in (('r8169', '!cdc_ether,!cdc_ncm'), ('cdc_ncm', '!cdc_ether'), ('cdc_ether', '!cdc_ncm')):
            for phone in ('rndis_host', 'ipheth'):
                with self.subTest(card=card, phone=phone):
                    cards(usb + lan, eth0=card, usb0=phone)
                    self.assertEqual(self.shell('./kiwi-stack address'), 'eth0 192.168.1.30/24 fixed\n')
                    self.shell('./kiwi-stack address 192.168.1.30/24 192.168.1.1')
                    self.assertEqual(matched(), ['!rndis_host,!ipheth,' + others])
                    self.assertIn('connection up kiwi-static ifname eth0', (self.home / 'calls').read_text())
        # a phone whose driver is a USB network card's too: the other card, whichever stands first, and a route without a gateway as well
        for phone in ('cdc_ncm', 'cdc_ether'):
            for routes in (usb + lan, lan + usb, 'default dev usb0 scope link\n' + lan, 'default dev usb0 scope link\ndefault dev eth0 scope link\n'):
                with self.subTest(phone=phone, routes=routes):
                    cards(routes, eth0='r8169', usb0=phone)
                    self.assertEqual(self.shell('./kiwi-stack address'), 'eth0 192.168.1.30/24 fixed\n')
                    self.shell('./kiwi-stack address 192.168.1.30/24 192.168.1.1')
                    self.assertEqual(matched(), ['!rndis_host,!ipheth,!cdc_ether,!cdc_ncm'])
        # a USB network card with the first route keeps the address beside a tunnel, which has no driver; a phone alone never does
        for card, others in (('cdc_ncm', '!cdc_ether'), ('cdc_ether', '!cdc_ncm')):
            for tunnel in ('default dev wg0 scope link metric 500\n', 'default via 10.9.0.1 dev tun0 metric 500\n'):
                with self.subTest(card=card, tunnel=tunnel):
                    cards(lan + tunnel, eth0=card)
                    self.assertEqual(self.shell('./kiwi-stack address'), 'eth0 192.168.1.30/24 fixed\n')
                    self.shell('./kiwi-stack address 192.168.1.30/24 192.168.1.1')
                    self.assertEqual(matched(), ['!rndis_host,!ipheth,' + others])
                    cards(lan + tunnel + usb, eth0=card, usb0='rndis_host')
                    self.assertEqual(self.shell('./kiwi-stack address'), 'eth0 192.168.1.30/24 fixed\n')
        for routes in (usb, 'default dev usb0 scope link\n'):
            cards(routes, usb0='rndis_host')
            self.assertIn("a phone's does not count", self.shell('./kiwi-stack address', 3))
        # a card without a driver of its own (a bridge), and a NetworkManager that does not know the setting: the address all the same
        cards(lan)
        self.assertIn('eth0 has 192.168.1.30/24 now', self.shell('touch old; ./kiwi-stack address 192.168.1.30/24 192.168.1.1'))
        self.assertIn('ipv4.addresses 192.168.1.30/24', (self.home / 'calls').read_text())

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

    def test_docker_route_warning(self):
        self.stack('docker')
        self.stub('docker', '''case "$*" in
            *NetworkSettings*) echo 172.18.0.4 ;;
            'container inspect'*) echo 'running|||abc|100|bridge|' ;;
            'inspect -f'*) echo running ;;
        esac''')
        self.stub('ip', '[[ "$*" == "-o route get 172.18.0.4" ]] && echo "$4 dev eth0"')
        for verb in ('verify', 'status'):
            result = self.shell('./kiwi-stack ' + verb)
            self.assertIn('kn-app', result)
            self.assertIn('routes 172.18.0.4 through eth0.', result)
        self.assertIn('A route warning does not fail the check.', USAGE)

    def test_docker_tang(self):
        self.stack('docker', 'STACK_SERVICES=kn-tang-home\n')
        self.env.update(KS_VERIFY_TRIES='1', KS_HEALTH_WAIT='5')
        self.stub('sleep', 'echo waited >> calls')
        self.stub('docker', r'''case "$1 $2" in
    'inspect -f') echo running ;;
    'container inspect')
        if [[ $4 == *Healthcheck.Test* ]]; then
            [[ $5 == abc ]] || exit 1
            printf '%s\0' 2000000000 CMD check 'a b' '$(touch host)' ''
            echo
        else echo "running|${TANG_STATE:-starting}|0 300000000000 3|abc|$(cat started)|bridge|"; fi ;;
    'exec abc')
        printf '<%s>' "${@:3}" >> calls
        [[ ! -e restart ]] || echo 101 > started
        [[ ! -e fail ]] ;;
esac''')
        self.assertIn('still starting', self.shell('echo 100 > started; touch calls; ./kiwi-stack status'))
        self.assertEqual((self.home / 'calls').read_text(), '')
        self.assertNotIn('still starting', self.shell('./kiwi-stack verify'))
        self.assertEqual((self.home / 'calls').read_text(), '<check><a b><$(touch host)><>')
        self.assertFalse((self.home / 'host').exists())
        self.assertIn('still starting', self.shell('touch restart; ./kiwi-stack verify'))
        self.assertIn('still starting', self.shell('touch fail; ./kiwi-stack verify'))
        self.assertIn('unhealthy', self.shell('TANG_STATE=unhealthy ./kiwi-stack verify', 1))
        self.assertIn('Docker runs Tang’s health check once inside the container', ' '.join(USAGE.split()))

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

    def bridge(self, runtime, dual, hold=False, full=False, rc=0):
        """Install the renderer's files through both apply paths. The engine's network survives a file write."""
        bundle = self.home / 'bundle'
        (bundle / 'quadlets').mkdir(parents=True, exist_ok=True)
        (bundle / 'quadlets/kn-app.container').write_text('[Container]\nImage=app:1\nNetwork=stack.network\nPublishPort=8080:80\n' + ('IP6=fd54::2\n' if dual and self.env.get('FIXED_IP') else ''))
        (bundle / 'quadlets/stack.network').write_text(
            '# kiwi-server stack\n[Network]\nNetworkName=knet\nSubnet=172.31.9.0/24\n' + ('IPv6=true\nSubnet=fd54::/64\n' if dual else ''))
        (bundle / 'docker-compose.yml').write_text(
            'services:\n  kn-app:\n    image: app:1\nnetworks:\n  other:\n    name: outside\n    external: true\n  local:\n    name: knet\n    driver: bridge\n' +
            ('    enable_ipv6: true\n' if dual else '') + '    driver_opts:\n      com.docker.network.enable_ipv6: "' +
            str(dual).lower() + '"\n    ipam:\n      config:\n        - subnet: 172.31.9.0/24\n' +
            ('        - subnet: fd54::/64\n' if dual else ''))
        (self.home / 'usr/local/bin').mkdir(parents=True, exist_ok=True)
        self.stub('usr/local/bin/kiwi-stack', 'echo "$*" >> calls')
        self.env['DRILL'] = str(self.home)
        self.stub('chown', 'exit 0')
        self.env.setdefault('KS_IPV6_SETTINGS', str(self.home / 'ipv6'))
        self.env.setdefault('KS_IPV6_DISABLE', str(self.home / 'disable'))
        (self.home / 'ipv6').mkdir(exist_ok=True)
        self.env.setdefault('KS_IPV6_ROUTES', str(self.home / 'routes'))
        (self.home / 'routes').touch()
        self.stub('systemctl', '''
            cd "$DRILL"
            case "$*" in
                "stop "*|"restart "*) echo "$*" >> calls ;;
                *is-active*kiwi-stack.service) [[ -e active ]]; exit ;;
            esac
            case "$*" in
                "start stack-network.service")
                    grep -q '^IPv6=true' etc/containers/systemd/stack.network && echo true > live || echo false > live ;;
                "is-active -q firewalld") exit 1 ;;
                "start kiwi-stack.target")
                    echo target >> calls
                    [[ ! -e refuse ]] || exit 1
                    if [[ ! -e live ]]; then
                        grep -q '^IPv6=true' etc/containers/systemd/stack.network && echo true > live || echo false > live
                    fi
                    if grep -q '^IP6=' etc/containers/systemd/kn-app.container; then grep -qx true live || exit 1; fi
                    touch running ;;
                "stop kn-ready.service"|"stop kn-lease.service") sed -i "/^${2%.service}$/d" attached ;;
                "stop kiwi-stack.service") rm -f active ;;
                "restart kiwi-stack.service")
                    if [[ -e nested ]]; then exec "$DRILL/kiwi-stack" start; fi
                    [[ ! -e refuse ]] || exit 1
                    touch active
                    if [[ -e ipv6/conf/lan.20/accept_ra ]]; then echo "ra $(cat ipv6/conf/lan.20/accept_ra)" >> calls; fi
                    if grep -q '^STACK_RUNTIME=podman$' etc/kiwi-server/stack.env; then
                        [[ ! -e live ]] || exit 0
                        grep -q '^IPv6=true' etc/containers/systemd/stack.network && echo true > live || echo false > live
                    elif grep -q '^    enable_ipv6: true' stack/docker-compose.yml; then echo true > live; else echo false > live; fi ;;
            esac
        ''')
        self.stub(runtime, '''
            cd "$DRILL"
            case "$*" in
                "network inspect knet")
                    [[ -f live ]] || exit 1
                    extra=''
                    if grep -qx true live; then extra=',{"subnet":"fd54::/64","gateway":"fd54::1"}'; fi
                    echo '[{"subnets":[{"subnet":"172.31.9.0/24","gateway":"172.31.9.1"}'"$extra"']}]'
                    exit ;;
                "ps --format json") echo '[]' ;;
                ps*"network=knet"*) [[ ! -f attached ]] || cat attached ;;
                "compose "*" --profile "*" rm "*)
                    echo "$*" >> calls
                    sed -i "/^${!#}$/d" attached ;;
                "network ls "*) echo knet; exit ;;
                "network inspect --format "*.Subnet*) echo "knet knet-kn 172.31.9.0/24"; exit ;;
                "network "*) echo "$*" >> calls; [[ ${!#} == knet ]] || exit 2 ;;
                "inspect "*NetworkMode*) echo "abc bridge true" ;;
                "image exists "*) exit 0 ;;
                "compose "*" down") echo down >> calls; [[ ! -e busy ]] || exit 1; rm -f live ;;
                "compose "*" up "*)
                    echo compose >> calls
                    if [[ -s attached && $* == *--remove-orphans* ]]; then echo orphans >> calls; fi
                    [[ ! -e refuse ]] || exit 1
                    if grep -q '^    enable_ipv6: true' stack/docker-compose.yml; then
                        [[ ! -e fail-dual ]] || exit 1
                        [[ ! -e live ]] || grep -qx true live || exit 1
                        echo true > live
                        [[ ! -e fail-app ]] || exit 1
                    elif [[ ! -e live ]]; then echo false > live; fi
                    touch running ;;
            esac
            case "$1 $2" in
                "network inspect")
                    if [[ $0 == *podman ]]; then [[ $4 == '{{.IPv6Enabled}}' ]] || exit 2
                    else [[ $4 == '{{.EnableIPv6}}' ]] || exit 2; fi
                    cat live ;;
                "network exists") [[ -e live ]] ;;
                "network rm") [[ ! -e busy && $3 != -f ]] && rm live ;;
            esac
        ''')
        (self.home / 'calls').write_text('')
        return self.shell(f'''
            . ./lib.sh
            KS_STACK_RUNTIME={runtime} KS_HOLD_RESTARTS={int(hold)}
            KS_STACK=1 KS_VERSION=1 KS_STACK_USER=root KS_STACK_PREFIX=kn KS_STACK_DIR=$PWD/stack
            KS_BUNDLE_DIR=$PWD/bundle KS_STACK_SELF=$PWD/kiwi-stack KS_STACK_SERVICES=(kn-app)
            KS_STACK_MODULES=(app) KS_STACK_FILES=(docker-compose.yml:0600) KS_STACK_UNITS=()
            KS_STACK_LEASED=() KS_STACK_READY=() KS_STACK_DIRS=() KS_STACK_IMAGES=() KS_STACK_QUADLETS=()
            KS_STACK_VPN_CONTAINER='' KS_STACK_MESH_SUBNET='' KS_STACK_MESH_VIA=''
            if [[ $KS_STACK_RUNTIME == podman ]]; then KS_STACK_QUADLETS=(stack.network kn-app.container); fi
            for f in chown ks_stack_snapshot ks_stack_hosts ks_stack_units_before ks_stack_verify ks_stack_stay \
                ks_stack_ready ks_stack_leased ks_stack_units_after ks_stack_old_images ks_stack_backup_first ks_stack_preflight \
                ks_retire_docker ks_resolved_restore ks_ensure_user ks_ensure_docker ks_add_to_group ks_ensure_podman ks_app_tools \
                ks_stack_host_prep ks_local_cache ks_stack_install_cli ks_cache_near ks_firewall_trust_stack ks_firewall_trust_mesh \
                ks_firewall_inner ks_firewall_lan ks_firewall_ra ks_vlans ks_time_service ks_time_sync_at_boot ks_time_servers ks_stack_pull ks_pull_waits \
                ks_stack_units ks_enable; do eval "$f() {{ :; }}"; done
            if [[ -e rules ]]; then KS_STACK_PORTS=(8080/tcp); else ks_stack_firewall() {{ :; }}; fi
            if [[ -e missing ]]; then KS_PULL_MISSING=(app:1); fi
            if [[ -n ${{CUT:-}} ]]; then
                eval "$(declare -f ks_replace | sed '1s/ks_replace/replace_before_cut/')"
                ks_replace() {{
                    replace_before_cut "$@"
                    if [[ ${{2##*/}} == "$CUT" ]]; then kill -KILL -- -$$; fi
                }}
            fi
            {"ks_stack_apply" if full else "ks_stack_parts"}
        ''', rc)

    def test_bridge(self):
        for runtime in ('docker', 'podman'):
            with self.subTest(runtime=runtime):
                self.settings.unlink(missing_ok=True)
                (self.home / 'active').unlink(missing_ok=True)
                (self.home / 'live').unlink(missing_ok=True)
                self.bridge(runtime, False)
                calls = self.home / 'calls'
                live = self.home / 'live'
                self.bridge(runtime, False)
                plain = 'network exists knet\n' if runtime == 'podman' else ''
                self.assertEqual(calls.read_text(), plain + 'up\n')
                self.bridge(runtime, True, full=True)
                self.assertEqual(live.read_text(), 'true\n')
                self.bridge(runtime, True)
                self.assertNotIn('restart', calls.read_text())
                self.assertNotIn('stop', calls.read_text())
                # A previous apply wrote the files but never changed the network.
                live.write_text('false\n')
                self.bridge(runtime, True)
                self.assertEqual(live.read_text(), 'true\n')
                self.assertEqual(calls.read_text().count('restart kiwi-stack.service'), 1)
                self.bridge(runtime, False)
                self.assertEqual(live.read_text(), 'false\n')
                self.bridge(runtime, False)
                self.assertEqual(calls.read_text(), plain + 'up\n')

    def test_bridge_already_changed(self):
        for runtime in ('docker', 'podman'):
            with self.subTest(runtime=runtime):
                self.settings.unlink(missing_ok=True)
                self.bridge(runtime, False)
                if runtime == 'podman':
                    path = self.home / 'etc/containers/systemd/stack.network'
                    path.write_text(path.read_text() + 'IPv6=false\n')
                else:
                    path = self.home / 'stack/docker-compose.yml'
                    path.write_text(path.read_text().replace('    driver_opts:', '    enable_ipv6: false\n    driver_opts:'))
                for dual in (True, False):
                    (self.home / 'live').write_text(str(dual).lower() + '\n')
                    self.bridge(runtime, dual)
                    self.assertNotRegex((self.home / 'calls').read_text(), 'stop|restart|network rm')

    def test_docker_stopped_bridge(self):
        self.bridge('docker', False)
        (self.home / 'active').unlink()
        self.bridge('docker', True)
        self.assertIn('down\nrestart kiwi-stack.service', (self.home / 'calls').read_text())

    def test_podman_network_waits_for_images(self):
        self.bridge('podman', False)
        self.bridge('podman', True, hold=True)
        self.shell('echo app:1 > etc/kiwi-server/pull-pending; ./kiwi-stack held', 1)
        self.assertNotIn('stop', (self.home / 'calls').read_text())
        self.assertTrue((self.settings.parent / 'whole-pending').exists())
        self.shell('rm etc/kiwi-server/pull-pending; ./kiwi-stack held')
        self.assertEqual((self.home / 'live').read_text(), 'true\n')

    def test_bridge_waiting_reload(self):
        self.bridge('podman', False)
        (self.home / 'missing').touch()
        self.assertIn('missing images', self.bridge('podman', True, full=True, rc=76))
        self.assertNotRegex((self.home / 'calls').read_text(), 'network rm|stop kiwi-stack.service')
        self.assertTrue((self.settings.parent / 'whole-pending').is_file())
        for cause in ('KS_IMAGES_WAITING', 'KS_PULL_MISSING'):
            with self.subTest(cause=cause):
                self.shell(f"""
                    . ./lib.sh
                    KS_STACK_DIR=$PWD KS_STACK_SERVICES=(kn-nginx) KS_STACK_PREFIX=kn KS_HOLD_RESTARTS=0
                    {cause}=(kn-app)
                    systemctl() {{ [[ $* == *is-active* ]]; }}
                    ks_proxy_take() {{ echo "$1" > reloaded; }}
                    echo kn-nginx > "$(ks_pending_reloads)"
                    touch "$(ks_conf_before)"
                    ks_podman_network_waits
                    [[ $(<reloaded) == kn-nginx && ! -e $(ks_pending_reloads) ]]
                    rm reloaded
                """)

    def test_podman_bridge_and_new_image(self):
        self.bridge('podman', False)
        path = self.home / 'etc/containers/systemd/kn-app.container'
        path.write_text(path.read_text().replace('app:1', 'app:old'))
        self.bridge('podman', True, hold=True)
        self.shell('./kiwi-stack held')
        self.assertEqual((self.home / 'live').read_text(), 'true\n')
        self.assertFalse((self.settings.parent / 'images-pending').exists())

    def test_podman_bridge_waits_for_backup(self):
        self.bridge('podman', False)
        self.bridge('podman', True, hold=True)
        (self.home / 'stack/kiwi').mkdir(exist_ok=True)
        self.stub('stack/kiwi/backup.sh', 'exit 1')
        self.shell('echo "app kn-app" > etc/kiwi-server/backup-pending; ./kiwi-stack held', 1)
        self.assertNotRegex((self.home / 'calls').read_text(), 'stop|restart|network rm')
        self.assertTrue((self.settings.parent / 'whole-pending').exists())
        self.stub('stack/kiwi/backup.sh', 'exit 0')
        self.shell('./kiwi-stack held')
        self.assertEqual((self.home / 'live').read_text(), 'true\n')

    def test_podman_bridge_verify(self):
        self.stack('podman', 'STACK_SERVICES="kn-app kn-new"\n')
        self.stub('systemctl', '[[ $* == "is-active kn-app.service" ]] && echo active')
        self.stub('podman', """[[ ${!#} == kn-app ]] && echo 'running|||abc|100|bridge|'""")
        (self.home / 'snapshot').write_text('kn-app abc running -\nkn-new - absent -\n')
        verify = 'KS_VERIFY_TRIES=1 KS_HEALTH_WAIT=0 KS_VERIFY_SNAPSHOT=snapshot KS_VERIFY_WAIT_NETWORK=1 ./kiwi-stack verify'
        self.assertIn('all kn-app running', self.shell(verify))
        self.stub('systemctl', 'echo failed')
        self.assertIn('not running: kn-app', self.shell(verify, 1))

    def test_bridge_missing_failure(self):
        self.env["FIXED_IP"] = "1"
        for full in (True, False):
            with self.subTest(full=full):
                self.bridge('podman', False)
                (self.home / 'active').unlink(missing_ok=True)
                for flag in ('refuse', 'missing'):
                    (self.home / flag).touch()
                self.bridge('podman', True, full=full, rc=76 if full else 0)
                for flag in ('refuse', 'missing'):
                    (self.home / flag).unlink()
                self.assertTrue((self.settings.parent / 'whole-pending').is_file())
                self.assertTrue((self.settings.parent / 'restart-pending').is_file())
                self.bridge('podman', True)

    def test_bridge_stale(self):
        self.bridge('podman', False)
        whole = self.settings.parent / 'whole-pending'
        for note in ('gone.network knet', 'stack.network previous'):
            whole.write_text(note + '\n')
            self.assertIn('obsolete', self.shell('"$PWD/kiwi-stack" held'))
            self.assertFalse(whole.exists())
            self.assertNotIn('network rm', (self.home / 'calls').read_text())
        whole.write_text('../bad.network knet\n')
        self.shell('"$PWD/kiwi-stack" held', 1)
        self.assertTrue(whole.exists())

    def test_bridge_profiles(self):
        self.env["FIXED_IP"] = "1"
        self.stub('nft', 'exit 0')
        inner = self.settings.parent / 'inner.nft'
        for runtime in ('docker', 'podman'):
            for action in ('held', 'start'):
                with self.subTest(runtime=runtime, action=action):
                    for path in ('live', 'active'):
                        (self.home / path).unlink(missing_ok=True)
                    self.settings.unlink(missing_ok=True)
                    self.bridge(runtime, False)
                    self.bridge(runtime, True, hold=True)
                    with self.settings.open('a') as f:
                        f.write('STACK_READY=kn-ready\nSTACK_LEASED=kn-lease\n')
                    attached = self.home / 'attached'
                    owned = 'kn-ready\nkn-lease\n'
                    attached.write_text(owned + 'outsider\nkn-other\n')
                    # (the subnet the network had before: it stays in the table for as long as the change waits)
                    inner.write_text('    ip daddr 10.99.9.0/24 jump stack\n')
                    cmd = f'"$PWD/kiwi-stack" {action}'
                    said = self.shell(cmd, 1 if action == 'held' else 0)
                    self.assertIn('Move the remaining containers (outsider kn-other) off knet and apply again.', said)
                    self.assertEqual(attached.read_text(), owned + 'outsider\nkn-other\n')
                    self.assertNotRegex((self.home / 'calls').read_text(), 'network rm|down|stop kiwi-stack.service|orphans')
                    self.assertTrue((self.settings.parent / 'whole-pending').is_file())
                    self.assertIn('10.99.9.0/24', inner.read_text())
                    attached.write_text(owned)
                    self.shell(cmd)
                    self.assertRegex(inner.read_text(), r'ip6? daddr \S+ jump stack')
                    self.assertNotIn('10.99.9.0/24', inner.read_text())
                    self.assertEqual(attached.read_text(), '')
                    self.assertEqual((self.home / 'live').read_text(), 'true\n')
                    self.assertFalse((self.settings.parent / 'whole-pending').exists())

    def test_held_restarts_settle_the_table(self):
        # Without a change of the network too: what the table of the stack's network had from before goes once nothing waits.
        self.stub('nft', 'exit 0')
        inner = self.settings.parent / 'inner.nft'
        self.stub('docker', 'exit 0')         # (the made-up systemctl says that it runs beside podman)
        for runtime in ('podman', 'docker'):
            with self.subTest(runtime=runtime):
                for path in ('live', 'active'):
                    (self.home / path).unlink(missing_ok=True)
                self.settings.unlink(missing_ok=True)
                self.bridge(runtime, False)
                inner.write_text('    ip daddr 10.99.9.0/24 jump stack\n')
                (self.settings.parent / 'restart-pending').write_text('kn-app\n')
                self.shell('./kiwi-stack held')
                self.assertIn('ip daddr 172.31.9.0/24 jump stack', inner.read_text())
                self.assertNotIn('10.99.9.0/24', inner.read_text())

    def test_podman_bridge_in_use(self):
        self.env["FIXED_IP"] = "1"
        self.bridge('podman', False)
        (self.home / 'busy').touch()
        self.assertIn('could not remove knet', self.bridge('podman', True, rc=1))
        self.assertTrue((self.settings.parent / 'whole-pending').exists())
        self.assertEqual((self.home / 'live').read_text(), 'false\n')
        self.assertNotIn('IP6=', (self.home / 'etc/containers/systemd/kn-app.container').read_text())
        (self.home / 'busy').unlink()
        self.bridge('podman', True)
        self.assertEqual((self.home / 'live').read_text(), 'true\n')

    def test_bridge_without_ipv6(self):
        self.env['KS_IPV6_SETTINGS'] = str(self.home / 'absent')
        for runtime in ('docker', 'podman'):
            with self.subTest(runtime=runtime):
                self.settings.unlink(missing_ok=True)
                (self.home / 'active').unlink(missing_ok=True)
                (self.home / 'live').unlink(missing_ok=True)
                for full in (False, True):
                    said = self.bridge(runtime, True, full=full)
                    self.assertEqual((self.home / 'live').read_text(), 'false\n')
                    self.assertEqual(said.count('The stack will use IPv4 only.'), 1)
                    self.assertIn('enable_ipv6: true', (self.home / 'bundle/docker-compose.yml').read_text())
                    self.assertNotIn('network inspect', (self.home / 'calls').read_text())
                self.assertNotIn('restart', (self.home / 'calls').read_text())

    def ra_host(self):
        self.stub('chown', 'exit 0')
        conf = self.home / 'ipv6/conf'
        for dev in ('all', 'default', 'lan.20', 'other', 'off', 'manual', 'knet'):
            (conf / dev).mkdir(parents=True, exist_ok=True)
            (conf / dev / 'forwarding').write_text('0\n')
            (conf / dev / 'accept_ra').write_text({'off': '0\n', 'manual': '2\n'}.get(dev, '1\n'))
        self.env.update(KS_IPV6_SETTINGS=str(conf.parent), KS_IPV6_ROUTES=str(self.home / 'routes'))
        # Linux marks default routers and advertised prefixes in column nine of /proc/net/ipv6_route.
        (self.home / 'routes').write_text(''.join(
            f'{"0"*32} 00 {"0"*32} 00 {"0"*32} 00000400 00000001 00000000 {flags} {dev}\n'
            for dev, flags in [('lan.20', '00050003'), ('other', '00000003'), ('off', '00050003'),
                               ('manual', '00040001'), ('knet', '00000001')]))
        return conf

    def test_bridge_forwarding(self):
        for runtime, full in (('docker', True), ('podman', False)):
            with self.subTest(runtime=runtime):
                self.settings.unlink(missing_ok=True)
                (self.home / 'active').unlink(missing_ok=True)
                (self.home / 'live').unlink(missing_ok=True)
                conf = self.ra_host()
                lan = conf / 'lan.20/accept_ra'
                before = {p: p.read_bytes() for p in conf.glob('*/*') if p != lan}
                self.bridge(runtime, False, full=full)
                self.assertEqual(lan.read_text(), '1\n')
                self.assertFalse((self.home / 'etc/sysctl.d').exists())
                self.bridge(runtime, True, full=full)
                self.assertEqual(lan.read_text(), '2\n')
                self.assertIn('ra 2\n', (self.home / 'calls').read_text())
                self.assertEqual(before, {p: p.read_bytes() for p in before})
                saved, = (self.home / 'etc/sysctl.d').glob('*.conf')
                self.assertEqual([line for line in saved.read_text().splitlines() if not line.startswith('#')],
                                 ['net/ipv6/conf/lan.20/accept_ra = 2'])
                stamp = (lan.stat().st_mtime_ns, saved.stat().st_mtime_ns)
                self.bridge(runtime, True, full=full)
                self.assertEqual(stamp, (lan.stat().st_mtime_ns, saved.stat().st_mtime_ns))
                saved.unlink()
                saved.parent.rmdir()

    def test_bridge_ra_refused(self):
        self.ra_host()
        (self.home / 'etc/sysctl.d').mkdir()
        (self.home / 'etc/sysctl.d/60-kiwi-stack-ra-lan.20.conf').write_text('# local settings\n')

        def installed():
            return {p: (p.read_bytes(), p.stat().st_mtime_ns) for folder in ('etc', 'stack', 'ipv6')
                    for p in (self.home / folder).rglob('*') if p.is_file()}
        for runtime in ('podman', 'docker'):
            self.settings.unlink(missing_ok=True)
            (self.home / 'stack/docker-compose.yml').unlink(missing_ok=True)
            self.bridge(runtime, False)
            before = installed()
            for full in (False, True):
                with self.subTest(runtime=runtime, full=full):
                    self.assertIn('differ', self.bridge(runtime, True, full=full, rc=1))
                    self.assertEqual(installed(), before)
                    self.assertEqual((self.home / 'calls').read_text(), '')
                    self.assertEqual((self.home / 'live').read_text(), 'false\n')

    def test_ra_rollback(self):
        conf = self.ra_host()
        routes = self.home / 'routes'
        routes.write_text(routes.read_text().replace('00000003 other', '00050003 other'))
        saved = self.home / 'etc/sysctl.d/60-kiwi-stack-ra-lan.20.conf'
        self.shell('. ./lib.sh; KS_STACK_RA=(none); ks_keep_ra')
        self.assertFalse(saved.exists())
        for failure in ('KS_IPV6_ROUTES=missing',
                        'ks_write() { [[ $1 != *other.conf ]] && cat > "$1"; }',
                        'printf() { [[ ${ra:-} == */other/accept_ra ]] || builtin printf "$@"; }',
                        'printf() { [[ ${ra:-} != */other/accept_ra ]] && builtin printf "$@"; }'):
            with self.subTest(failure=failure):
                saved.parent.mkdir(exist_ok=True)
                self.shell('. ./lib.sh; ' + failure + '; ks_keep_ra', 1)
                self.assertEqual((conf / 'lan.20/accept_ra').read_text(), '1\n')
                self.assertEqual((conf / 'other/accept_ra').read_text(), '1\n')
                self.assertFalse(list(saved.parent.iterdir()))
        saved.write_text('net/ipv6/conf/lan.20/accept_ra = 2\n')
        self.shell('. ./lib.sh; ks_keep_ra')
        self.assertEqual((conf / 'lan.20/accept_ra').read_text(), '2\n')

    def test_bridge_ra_held(self):
        for runtime in ('podman', 'docker'):
            with self.subTest(runtime=runtime):
                self.settings.unlink(missing_ok=True)
                self.bridge(runtime, False)
                self.bridge(runtime, True, hold=True)
                self.ra_host()
                self.shell('./kiwi-stack held')
                self.assertIn('ra 2\n', (self.home / 'calls').read_text())

    def test_bridge_change_edges(self):
        for runtime in ('docker', 'podman'):
            with self.subTest(runtime=runtime):
                for name in ('live', 'active'):
                    (self.home / name).unlink(missing_ok=True)
                self.settings.unlink(missing_ok=True)
                self.bridge(runtime, True)
                self.bridge(runtime, False, hold=True)
                self.bridge(runtime, True)
                self.assertNotRegex((self.home / 'calls').read_text(), 'stop|restart kiwi-stack|network rm')
                file = self.home / ('stack/docker-compose.yml' if runtime == 'docker' else 'etc/containers/systemd/stack.network')
                file.write_text(file.read_text().replace('fd54:', 'fd55:'))
                self.bridge(runtime, True)
                self.assertIn('restart kiwi-stack.service', (self.home / 'calls').read_text())
        self.shell(r"""
            . ./lib.sh
            [[ $(ks_network_v4 <<< $'[Container]\nNetwork=stack.network:ip6=fd54::2') == $'[Container]\nNetwork=stack.network' ]]
            [[ $(ks_network_v4 <<< $'networks:\n  local:\n    enable_ipv6:\tyes') == $'networks:\n  local:' ]]
        """)

    def test_bridge_ra_none(self):
        self.bridge('docker', False)
        self.env['KS_STACK_RA'] = 'none'
        self.bridge('docker', True, hold=True)
        del self.env['KS_STACK_RA']
        conf = self.ra_host()
        self.shell('./kiwi-stack held')
        self.assertEqual((conf / 'lan.20/accept_ra').read_text(), '1\n')

    def test_bridge_stop_failure(self):
        self.shell('''
            . ./lib.sh
            systemctl() { return 1; }
            podman() { echo "$*" >> calls; }
            ks_podman_remove_network knet
        ''', 1)
        self.assertFalse((self.home / 'calls').exists())
        self.shell('''
            . ./lib.sh
            systemctl() { :; }
            podman() { echo "$*" >> calls; }
            ks_podman_remove_network knet -f
        ''')
        self.assertEqual((self.home / 'calls').read_text(), 'network rm -f knet\n')
        self.assertIn('could not be cleared', self.shell(r"""
            . ./lib.sh
            KS_STACK_RUNTIME=podman
            podman() { echo false; }
            echo 'stack.network knet' > "$(ks_pending_whole)"
            rm() { return 1; }
            ks_bridge_changed knet $'[Network]\nIPv6=true' '[Network]' 1 'stack.network knet'
        """, 1))

    def test_bridge_stale_after_apply(self):
        self.bridge('podman', False)
        self.bridge('podman', True, hold=True)
        network = self.home / 'etc/containers/systemd/stack.network'
        network.write_text(network.read_text().replace('knet', 'renamed'))
        self.shell('./kiwi-stack held')
        self.assertNotIn('network rm', (self.home / 'calls').read_text())
        self.assertFalse((self.settings.parent / 'whole-pending').exists())
        self.assertIn('NetworkName=renamed', network.read_text())

    def test_bridge_change_withdrawn_before_window(self):
        for runtime in ('docker', 'podman'):
            with self.subTest(runtime=runtime):
                self.settings.unlink(missing_ok=True)
                (self.home / 'active').unlink(missing_ok=True)
                (self.home / 'live').unlink(missing_ok=True)
                self.bridge(runtime, False)
                self.bridge(runtime, True, hold=True)
                self.bridge(runtime, False)
                self.assertNotRegex((self.home / 'calls').read_text(), 'stop|restart kiwi-stack|network rm')
                self.assertFalse((self.settings.parent / 'whole-pending').exists())

    def test_docker_bridge_before_daemon(self):
        self.bridge('docker', True)
        self.ra_host()
        self.shell(''' . ./lib.sh
            KS_STACK_RUNTIME=docker KS_STACK_DIR=$PWD/stack KS_STACK_IMAGES=(app:1)
            ks_image_here() { [[ $(<ipv6/conf/lan.20/accept_ra) == 2 ]]; }
            ks_stack_parts_ready
        ''')

    def test_bridge_ufw(self):
        lib = self.home / 'lib.sh'
        text = lib.read_text().replace('/usr/bin/python3 -I', '/usr/bin/python3 -B')
        for module in ('common', 'frontend', 'util'):
            text = text.replace('from ufw.' + module + ' import', 'from test_ufw import')
        lib.write_text(text.replace('from test_ufw import UFWRule', 'import os\nos.chdir(os.environ["DRILL"])\nfrom test_ufw import UFWRule'))
        self.env['PYTHONPATH'] = str(ROOT / 'tests')
        self.stub('ufw', 'echo "Status: active"')
        rules = self.home / 'rules'
        rules.write_text('[]')
        self.bridge('podman', False)
        for action in ('apply', 'held', 'start'):
            for dual in (True, False):
                with self.subTest(action=action, dual=dual):
                    before = rules.read_bytes()
                    self.bridge('podman', dual, hold=action != 'apply')
                    if action != 'apply':
                        self.assertEqual(before, rules.read_bytes())
                        self.shell('"$PWD/kiwi-stack" ' + action)
                    for family in (False, True):
                        ports = {(r['forward'], r['dport']) for r in json.loads(rules.read_text()) if r['v6'] == family}
                        want = {(False, '53'), (False, '8080'), (True, 'any'), (True, '80')}
                        self.assertEqual(ports, want if dual or not family else set())
        self.bridge('podman', True)
        self.stub('ss', 'exit 1')
        self.assertIn('aardvark-dns', self.bridge('podman', False))
        self.assertFalse(any(r['v6'] for r in json.loads(rules.read_text())))

    def test_bridge_cut(self):
        self.env["FIXED_IP"] = "1"
        for runtime in ('docker', 'podman'):
            for path in ('live', 'active'):
                (self.home / path).unlink(missing_ok=True)
            self.settings.unlink(missing_ok=True)
            self.bridge(runtime, False)
            files = {'docker-compose.yml': 'stack'} if runtime == 'docker' else {
                'stack.network': 'etc/containers/systemd', 'kn-app.container': 'etc/containers/systemd'}
            for cut in ('whole-pending', *files):
                for recover in ('start', 'apply'):
                    for dual in (True, False):
                        with self.subTest(runtime=runtime, cut=cut, recover=recover, dual=dual):
                            self.env['CUT'] = cut
                            try:
                                self.bridge(runtime, dual, rc=-9)
                            finally:
                                del self.env['CUT']
                            note = self.settings.parent / 'whole-pending'
                            self.assertGreater(note.stat().st_size, 0)
                            self.assertEqual(note.stat().st_mode & 0o777, 0o600)
                            if recover == 'apply':
                                self.bridge(runtime, dual)
                            else:
                                self.shell('"$PWD/kiwi-stack" start')
                            self.assertFalse(note.exists())
                            self.assertEqual((self.home / 'live').read_text(), str(dual).lower() + '\n')
                            for name, folder in files.items():
                                source = 'bundle' if runtime == 'docker' else 'bundle/quadlets'
                                self.assertEqual((self.home / folder / name).read_bytes(), (self.home / source / name).read_bytes())

    def test_bridge_compose_blocks(self):
        self.ra_host()
        self.bridge('docker', False)
        file = self.home / 'stack/docker-compose.yml'
        file.write_text('services:\n  app:\n    enable_ipv6: true\nnetworks:\n  local:\n    name: knet\n')
        self.shell('. ./lib.sh; KS_STACK_RUNTIME=docker KS_STACK_DIR=$PWD/stack; ks_docker_ra')
        self.assertEqual((self.home / 'ipv6/conf/lan.20/accept_ra').read_text(), '1\n')
        for value in ('yes', '1', 'true'):
            file.write_text(f'networks:\n  ext:\n    name: outside\n  local:\n    enable_ipv6:\t{value}\n    name: "knet"\n  next:\n    name: nope\n')
            self.shell('. ./lib.sh; KS_STACK_RUNTIME=docker KS_STACK_DIR=$PWD/stack; KS_BEFORE_NETWORKS=$(ks_compose_networks); ks_compose_changed')

    def test_bridge_start(self):
        self.env["FIXED_IP"] = "1"
        for runtime in ('docker', 'podman'):
            with self.subTest(runtime=runtime):
                self.settings.unlink(missing_ok=True)
                self.bridge(runtime, False)
                whole = self.settings.parent / 'whole-pending'
                for dual in (True, False):
                    self.bridge(runtime, dual, hold=True)
                    self.shell('touch refuse; "$PWD/kiwi-stack" start', 1)
                    self.assertTrue(whole.exists())
                    self.shell('rm refuse; ./kiwi-stack start')
                    self.assertEqual((self.home / 'live').read_text(), str(dual).lower() + '\n')
                    self.assertFalse(whole.exists())
                    self.assertNotIn('stop kiwi-stack.service', (self.home / 'calls').read_text())

    def test_bridge_service_fallback(self):
        self.bridge('docker', False)
        self.bridge('docker', True, hold=True)
        self.shell('touch nested fail-dual; ./kiwi-stack held', 1)
        self.assertTrue((self.home / 'running').exists())
        self.assertEqual((self.home / 'live').read_text(), 'false\n')
        self.assertTrue((self.settings.parent / 'whole-pending').is_file())
        self.shell('rm fail-dual; ./kiwi-stack held')
        self.assertEqual((self.home / 'live').read_text(), 'true\n')
        self.assertFalse((self.settings.parent / 'whole-pending').exists())

    def test_bridge_fallback_after_creation(self):
        self.bridge('docker', False)
        self.bridge('docker', True, hold=True)
        self.shell('touch nested fail-app; ./kiwi-stack held', 1)
        self.assertTrue((self.home / 'running').exists())
        self.assertEqual((self.home / 'live').read_text(), 'true\n')
        self.assertNotIn('enable_ipv6: true', (self.home / 'stack/docker-compose.yml').read_text())
        self.assertTrue((self.settings.parent / 'whole-pending').is_file())
        self.shell('rm fail-app; ./kiwi-stack held')
        self.assertFalse((self.settings.parent / 'whole-pending').exists())

    def test_bridge_ra_cut(self):
        self.bridge('docker', False)
        self.env['CUT'] = 'whole-pending'
        self.bridge('docker', True, rc=-9)
        self.ra_host()
        (self.home / 'etc/sysctl.d').mkdir()
        (self.home / 'etc/sysctl.d/60-kiwi-stack-ra-lan.20.conf').write_text('# local settings\n')
        installed = self.home / 'stack/docker-compose.yml'
        before = installed.stat().st_mtime_ns
        self.shell('"$PWD/kiwi-stack" start')
        self.assertEqual(installed.stat().st_mtime_ns, before)
        self.assertTrue((self.settings.parent / 'whole-pending').is_file())

    def test_bridge_image_still_to_come(self):
        """A restart before the new image is there starts the old one, on the bridge it finds."""
        self.env['FIXED_IP'] = '1'
        unit = self.home / 'etc/containers/systemd/kn-app.container'
        for dual in (True, False):
            for refuse in (False, True):
                with self.subTest(dual=dual, refuse=refuse):
                    for path in (self.home / 'live', self.home / 'active', self.settings, self.settings.parent / 'whole-pending'):
                        path.unlink(missing_ok=True)
                    self.bridge('podman', not dual)
                    old = unit.read_text()
                    self.bridge('podman', dual, hold=True)
                    note = self.settings.parent / 'whole-pending'
                    lines = note.read_text().splitlines()
                    at = next(i for i, x in enumerate(lines) if x.startswith('@ kn-app.container '))
                    fields = lines[at].split(' ')
                    new = base64.b64decode(fields[3]).decode().replace('app:1', 'app:2')
                    lines[at] = ' '.join([*fields[:3], base64.b64encode(new.encode()).decode()])
                    note.write_text('\n'.join(lines) + '\n')
                    unit.write_text(old)
                    (self.settings.parent / 'pull-pending').write_text('app:2\n')
                    if refuse:
                        self.shell('touch refuse; "$PWD/kiwi-stack" start', 1)
                        self.assertNotIn('IP6=', unit.read_text())
                        self.shell('rm refuse')
                    self.shell('"$PWD/kiwi-stack" start')
                    self.assertIn('Image=app:1', unit.read_text())
                    (self.settings.parent / 'pull-pending').unlink()

    def test_bridge_way_back_noted_again(self):
        """A second apply while the way back to IPv4 waits: its ports count, not those of the first."""
        self.bridge('podman', True)
        self.bridge('podman', False, hold=True)
        note = self.settings.parent / 'whole-pending'
        note.write_text(re.sub('(?m)^@ports .*', '@ports 1/tcp', note.read_text()))
        self.bridge('podman', False, hold=True)
        self.assertNotIn('@ports 1/tcp', note.read_text())
        self.assertIn('@want false knet stack.network', note.read_text())
        self.shell('./kiwi-stack held')
        self.assertFalse(note.exists())
        self.bridge('podman', False, hold=True)
        self.assertFalse(note.exists())

    def test_whole_start_failure(self):
        """With an image missing, a stack without IPv6 goes on as ever; only a bridge change stays noted."""
        script = """
            . ./lib.sh
            KS_STACK_RUNTIME=docker KS_HELD=0
            mkdir -p etc/kiwi-server
            printf '%s' '{note}' > "$(ks_pending_whole)"
            ks_restart_whole() {{ return 1; }}
            ks_or_missing() {{ echo missing; }}
            ks_apply_whole
            [[ $KS_HELD == {held} && {there} -e $(ks_pending_whole) ]]
        """
        self.stack('docker')
        self.env['KS_PENDING'] = str(self.settings.parent / 'restart-pending')
        self.assertIn('missing', self.shell(script.format(note='', held=0, there='!')))
        self.assertIn('missing', self.shell(script.format(note='docker', held=1, there='')))

    def test_bridge_start_busy(self):
        self.env["FIXED_IP"] = "1"
        for runtime in ('docker', 'podman'):
            with self.subTest(runtime=runtime):
                self.settings.unlink(missing_ok=True)
                (self.home / 'running').unlink(missing_ok=True)
                (self.home / "live").unlink(missing_ok=True)
                (self.home / "active").unlink(missing_ok=True)
                self.bridge(runtime, False)
                self.bridge(runtime, True, hold=True)
                said = self.shell('touch busy; "$PWD/kiwi-stack" start')
                self.assertIn('pending', said)
                self.assertTrue((self.home / 'running').exists())
                self.assertTrue((self.settings.parent / 'whole-pending').exists())
                self.assertEqual((self.home / 'live').read_text(), 'false\n')
                self.shell('rm busy; "$PWD/kiwi-stack" start')
                self.assertEqual((self.home / 'live').read_text(), 'true\n')
                self.assertFalse((self.settings.parent / 'whole-pending').exists())

    def test_bridge_withdraw_after_fallback(self):
        for runtime in ('docker', 'podman'):
            with self.subTest(runtime=runtime):
                for path in ('live', 'active'):
                    (self.home / path).unlink(missing_ok=True)
                self.settings.unlink(missing_ok=True)
                self.bridge(runtime, False)
                self.bridge(runtime, True, hold=True)
                self.shell('touch busy; ./kiwi-stack start; rm busy')
                self.bridge(runtime, False)
                self.assertEqual((self.home / 'live').read_text(), 'false\n')
                self.assertNotRegex((self.home / 'calls').read_text(), 'network rm|restart kiwi-stack|down')
                self.assertFalse((self.settings.parent / 'whole-pending').exists())

    def test_bridge_cleanup(self):
        for command in ('held', 'start'):
            for runtime in ('docker', 'podman'):
                with self.subTest(runtime=runtime, command=command):
                    for path in ('live', 'active'):
                        (self.home / path).unlink(missing_ok=True)
                    self.settings.unlink(missing_ok=True)
                    self.bridge(runtime, False)
                    self.bridge(runtime, True, hold=True)
                    notes = ('names-pending', 'reload-pending', 'images-pending', 'units-pending', 'nginx.conf-before')
                    for note in notes:
                        (self.settings.parent / note).write_text('kn-old\n')
                    self.shell(f'"$PWD/kiwi-stack" {command}')
                    for note in (*notes, 'restart-pending', 'whole-pending'):
                        self.assertFalse((self.settings.parent / note).exists(), note)

    def test_bridge_window(self):
        for runtime in ('podman', 'docker'):
            with self.subTest(runtime=runtime):
                self.settings.unlink(missing_ok=True)
                (self.home / 'active').unlink(missing_ok=True)
                (self.home / 'live').unlink(missing_ok=True)
                self.bridge(runtime, False)
                calls = self.home / 'calls'
                whole = self.settings.parent / 'whole-pending'
                for dual in (True, False):
                    for full in (False, True):
                        self.bridge(runtime, dual, hold=True, full=full)
                        self.assertTrue(whole.exists())
                        self.assertNotRegex(calls.read_text(), r'stop|restart|network rm|^up')
                    self.shell('touch refuse; ./kiwi-stack held', 1)
                    self.assertTrue(whole.exists())
                    self.shell('rm refuse; ./kiwi-stack held')
                    self.assertEqual((self.home / 'live').read_text(), str(dual).lower() + '\n')
                    self.assertFalse(whole.exists())
                    self.bridge(runtime, dual)
                    self.assertNotRegex(calls.read_text(), 'stop|restart|network rm')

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

    def test_held_while_the_app_sleeps(self):
        """It wakes on its new image: while the backup before that is owed, both notes stay, and the next window tries again."""
        self.stack('podman', 'STACK_SERVICES="kn-app"\n')
        etc = self.settings.parent
        self.stub('podman', 'exit 0')
        self.stub('systemctl', 'echo "$*" >> calls')
        self.shell('mkdir -p run/kiwi-stack/sleeping kiwi/backup; touch run/kiwi-stack/sleeping/kn-app kiwi/backup/last-success')
        for works, rc in ((False, 1), (True, 0)):
            (etc / 'restart-pending').write_text('kn-app\n')
            (etc / 'backup-pending').write_text('app kn-app\n')
            self.stub('kiwi/backup.sh', 'exit 0' if works else 'exit 1')
            self.shell('./kiwi-stack held', rc)
            self.assertEqual([(etc / name).exists() for name in ('restart-pending', 'backup-pending')], [not works] * 2)
        self.assertNotIn('restart kn-app', (self.home / 'calls').read_text() if (self.home / 'calls').exists() else '')

    def test_a_filesystem_without_fsync(self):
        """Some refuse it (EINVAL): the file is written all the same."""
        self.stack('podman')
        self.stub('sync', 'echo "sync: error syncing: Invalid argument" >&2; exit 1')
        self.shell("""eval "$(sed -n '/^replace_file()/,/^}/p; /^sync_file()/,/^}/p' kiwi-stack)"; echo new > a; replace_file a b; grep -qx new b""")

    def test_cannot_save_held_restarts(self):
        pending = self.settings.parent / 'restart-pending'
        pending.write_text('kn-old\n')
        for runtime in ('podman', 'docker'):
            for failure in ('sort() { return 1; }', 'ks_sync() { return 1; }'):
                with self.subTest(runtime=runtime, failure=failure):
                    result = self.shell(f'''. ./lib.sh
                        KS_STACK_RUNTIME={runtime} KS_HOLD_RESTARTS=1
                        {failure}
                        if ks_stack_hold kn-old kn-app; then echo held; fi
                    ''', 1)
                    self.assertIn(f'The restarts could not be saved in {pending}. Check the disk and apply again.', result)
                    self.assertEqual(pending.read_text(), 'kn-old\n')

    def test_docker_hold_apply(self):
        self.stack('docker', 'STACK_SERVICES="kn-app kn-db kn-web kn-new"\n')
        self.stub('systemctl', 'if [[ $1 == restart ]]; then echo "$*" >> calls; fi')
        self.stub('docker', '''
            s=${!#}
            case "$*" in
                *HostConfig.NetworkMode*)
                    [[ $s != kn-new || -f made ]] || exit 1
                    echo "$s$(cat "$s" 2>/dev/null) bridge true" ;;
                *Mounts*) [[ $s != kn-app ]] || echo "$PWD/app.conf" ;;
                *config-hash*) echo "old i1 $s:1" ;;
                *Config.Image*) echo "i1 $s:1" ;;
                *"config --hash"*) echo "$s old" ;;
                "image inspect"*) if [[ $s == kn-web:1 ]]; then echo i2; else echo i1; fi ;;
                "compose "*" up "*)
                    if [[ $* == *--no-recreate* ]]; then echo add >> calls; touch made
                    else echo replace >> calls; [[ ! -e refuse ]] || exit 1; touch made; echo new | tee kn-web > kn-db; fi ;;
                "restart "*) echo "$*" >> calls ;;
            esac
        ''')
        self.shell('''
            mkdir -p usr/local/bin kiwi
            ln -s "$PWD/kiwi-stack" usr/local/bin/kiwi-stack
            printf 'services:\n  kn-db:\n    image: db:1\nnetworks:\n  lan: {}\n' > docker-compose.yml
            echo old > app.conf
        ''')
        apply = '''. ./lib.sh
            KS_STACK_RUNTIME=docker KS_STACK_DIR=$PWD KS_STACK_PREFIX=kn KS_HOLD_RESTARTS=1
            KS_STACK_FILES=(app.conf:0644 docker-compose.yml:0644) KS_STACK_SERVICES=(kn-app kn-db kn-web kn-new)
            KS_STACK_UNITS=() KS_STACK_QUADLETS=() KS_STACK_LEASED=()
            ks_stack_remember
            echo new > app.conf; sed -i s/db:1/db:2/ docker-compose.yml
            ks_stack_compare; ks_stack_note_pending
            ks_docker_runs
            ks_docker_up
            [[ $KS_HELD == 1 && $KS_DOCKER_WHOLE == 0 ]]
            ks_stack_units_after 0
        '''
        etc = self.settings.parent
        pending = etc / 'restart-pending'
        backups = etc / 'backup-pending'
        units = etc / 'units-pending'
        calls = self.home / 'calls'
        failure = self.shell('''. ./lib.sh
            KS_STACK_RUNTIME=docker KS_HOLD_RESTARTS=1
            ks_replace() { return 1; }
            ks_stack_hold kn-web
        ''', 1)
        self.assertIn('The restarts could not be saved', failure)
        self.assertFalse(pending.exists())
        units.touch()
        for _ in range(2):
            self.shell(apply)
            self.assertEqual(pending.read_text().splitlines(), ['kn-app', 'kn-db', 'kn-web'])
            self.assertEqual(units.read_text(), 'held\n')
        self.assertEqual(set(calls.read_text().splitlines()), {'add'})
        backups.write_text('db kn-db\n')
        self.stub('kiwi/backup.sh', 'echo "$*" >> calls; [[ ! -e fail ]]')
        calls.write_text('')
        self.shell('echo db:2 > etc/kiwi-server/pull-pending; ./kiwi-stack held', 1)
        self.assertEqual(calls.read_text(), '')
        (etc / 'pull-pending').unlink()
        self.shell('touch fail; ./kiwi-stack held', 1)
        self.assertEqual(calls.read_text(), 'backup db\n')
        self.shell('rm fail; touch refuse; ./kiwi-stack held', 1)
        self.assertTrue(all(f.exists() for f in (pending, backups, units)))
        self.shell('rm refuse; ./kiwi-stack held')
        self.assertEqual(calls.read_text().splitlines()[-3:], ['backup db', 'replace', 'restart kn-app'])
        self.assertFalse(any(f.exists() for f in (pending, backups, units)))
        calls.write_text('')
        self.shell(apply.replace('s/db:1/db:2/', 's/lan:/newlan:/'))
        self.assertEqual(calls.read_text(), '')
        self.assertTrue((etc / 'whole-pending').exists())
        self.stub('systemctl', 'exit 1')
        self.shell('./kiwi-stack held', 1)
        self.assertTrue((etc / 'whole-pending').exists())
        self.stub('systemctl', 'echo "$*" >> calls')
        self.shell('./kiwi-stack held')
        self.assertEqual(calls.read_text(), 'restart kiwi-stack.service\n')
        self.assertIn('Docker starts new services without replacing running containers.', ' '.join(APPLY.split()))

    def test_docker_hold_shared_network_changes(self):
        self.shell('mkdir -p usr/local/bin')
        self.stub('usr/local/bin/kiwi-stack', '[[ $1 == up && $KS_DOCKER_NO_RECREATE == 1 ]]')
        self.stub('docker', '''
            case "$*" in
                *HostConfig.NetworkMode*) echo "id container:vpn true" ;;
                *Config.Image*) echo "old img:1" ;;
                "image inspect "*) if [[ ${!#} == img:2 ]]; then echo new; else echo old; fi ;;
            esac
        ''')
        for setting in ('env_file: ./app.env', f'env_file: ["base.env", "{self.home}/app.env"]',
                        'env_file:\n      - base.env\n      - "app.env"', 'image: "img:2"'):
            with self.subTest(setting=setting):
                (self.home / 'docker-compose.yml').write_text(
                    f'services:\n  app:\n    network_mode: service:vpn\n    {setting}\n'
                    '  other:\n    network_mode: service:vpn\n    env_file: base.env\n    volumes:\n      - app.env\n')
                self.shell('''. ./lib.sh
                    KS_STACK_RUNTIME=docker KS_STACK_DIR=$PWD KS_STACK_SERVICES=(app other) KS_HOLD_RESTARTS=1
                    KS_STACK_FILES=(app.env:0600) KS_STACK_UNITS=() KS_STACK_QUADLETS=()
                    rm -f "$KS_PENDING"
                    echo old > app.env
                    ks_stack_remember
                    if ! grep -q 'image:' docker-compose.yml; then echo new > app.env; fi
                    ks_stack_compare
                    ks_docker_up
                ''')
                pending = self.settings.parent / 'restart-pending'
                self.assertEqual(pending.read_text() if pending.exists() else '', 'app\n')

    def test_docker_only_kept(self):
        self.shell('mkdir -p usr/local/bin; touch docker-compose.yml')
        self.stub('usr/local/bin/kiwi-stack', '[[ $1 == up && $KS_DOCKER_NO_RECREATE == 1 ]]')
        for kept in ('echo app > "$KS_PENDING"', 'KS_KEPT_DUE=(app)', 'KS_IMAGES_WAITING=(app)'):
            with self.subTest(kept=kept):
                self.shell('''. ./lib.sh
                    KS_STACK_RUNTIME=docker KS_STACK_DIR=$PWD KS_STACK_SERVICES=(app) KS_STACK_PREFIX=kn
                    KS_HOLD_RESTARTS=1 KS_HELD=0 KS_KEPT=(app) KS_STACK_UNITS=()
                    rm -f "$KS_PENDING"
                    touch "$(ks_pending_units)"
                ''' + kept + '''
                    ks_docker_up
                    ks_stack_units_after 0
                    [[ $KS_HELD == 1 && $(cat "$(ks_pending_units)") == held ]]
                ''')

    def test_docker_hold_profiles_and_network(self):
        self.stack('docker', 'STACK_SERVICES="kn-app kn-new"\n')
        self.stub('docker', '''
            case "$*" in
                compose*) echo "$*" >> calls ;;
                "inspect -f "*" kn-app") echo running ;;
                "container inspect "*" kn-app") echo 'running|||abc|100|bridge|' ;;
            esac
        ''')
        self.shell('''. ./lib.sh
            KS_STACK_RUNTIME=docker KS_STACK_DIR=$PWD KS_STACK_READY=(kn-ready) KS_STACK_LEASED=(kn-lease)
            KS_LEASE_BIN=$PWD/no-lease
            KS_HELD=1 ks_stack_ready
            KS_HELD=1 ks_stack_leased 0
            KS_HOLD_RESTARTS=1 ks_stack_ready
            KS_HOLD_RESTARTS=1 ks_stack_leased 0
            KS_IMAGES_WAITING=(kn-lease)
            ks_stack_ready
            ks_stack_leased 0
        ''')
        calls = (self.home / 'calls').read_text().splitlines()
        self.assertEqual(len(calls), 6)
        for line in calls:
            self.assertIn('up --no-start --no-recreate', line)
        result = self.shell('''. ./lib.sh
            mkdir -p usr/local/bin
            ln -s "$PWD/kiwi-stack" usr/local/bin/kiwi-stack
            export KS_VERIFY_TRIES=1 KS_HEALTH_WAIT=0
            KS_VERIFY_SNAP=$PWD/snapshot
            printf 'kn-app abc running -\nkn-new - absent -\n' > snapshot
            KS_WAIT_NETWORK=1 ks_stack_verify
            [[ $KS_VERIFY_FAILED == 0 ]]
        ''')
        self.assertIn('all kn-app running', result)
        self.assertIn('kn-new', self.shell('KS_VERIFY_TRIES=1 ./kiwi-stack verify', 1))

    def test_docker_verify_empty_snapshot(self):
        self.stack('docker')
        result = self.shell(': > snapshot; KS_VERIFY_TRIES=1 KS_VERIFY_WAIT_NETWORK=1 KS_VERIFY_SNAPSHOT=snapshot ./kiwi-stack verify', 1)
        self.assertIn('not running: kn-app', result)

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

    def docker_start(self, settings):
        return self.shell('''
            eval "$(sed -n '/^up_all_now() {/,/^}/p; /^with_what_needs() {/,/^}/p; /^compose_look() {/,/^}/p' kiwi-stack)"
            STACK_SERVICES="vpn app peer db web" STACK_DIR=$PWD KIWI_LEASE_RUN=$PWD
            wait_for_stack_disks() { :; }; disks_look() { :; }; kept_down() { return 1; }
            checked_no() { echo "${CHECK:-}"; }; off_disk() { echo "${DISK:-}"; }
            pgrep() { return 1; }
            compose() { if [[ $1 == config ]]; then printf '%s\\n' $STACK_SERVICES; else echo "$*"; fi; }
        ''' + settings + ' up_all_now').splitlines()

    def test_docker_hold_removals(self):
        (self.home / 'docker-compose.yml').write_text('services:\n  app:\n    depends_on: [vpn]\n')
        for case in ('CHECK=vpn', 'DISK=app', 'DISK=app STACK_LEASED=app', 'DOCKER_BATCH=app'):
            with self.subTest(case=case):
                calls = self.docker_start('KS_DOCKER_NO_RECREATE=1 ' + case)
                self.assertEqual(len(calls), 1, calls)
                self.assertIn('--no-recreate', calls[0])
                self.assertNotIn('--remove-orphans', calls[0])
                if case == 'CHECK=vpn':
                    self.assertEqual(calls[0].split()[-3:], ['peer', 'db', 'web'])

    def test_docker_keep_network(self):
        (self.home / 'docker-compose.yml').write_text(
            'services:\n  app:\n    network_mode: "service:peer"\n    depends_on: [db]\n'
            '  peer:\n    network_mode: service:vpn\n  web:\n    network_mode: service:vpn\n')
        for case in ('', 'DISK=vpn', 'DISK=db', 'CHECK=vpn', 'CHECK=app'):
            with self.subTest(case=case):
                calls = self.docker_start('KS_DOCKER_KEEP=app ' + case)
                expected = ['rm --stop --force db'] if case == 'DISK=db' else []
                self.assertEqual(calls, expected + ['up --detach --remove-orphans --no-deps db'])
        with (self.home / 'docker-compose.yml').open('a') as compose:
            compose.write('    profiles: [kiwi-leased]\n')
        calls = self.docker_start('KS_DOCKER_KEEP=app DISK=web STACK_LEASED=web')
        self.assertEqual(calls, ['up --detach --remove-orphans --no-deps db'])

    def test_docker_keep_live_network(self):
        # Compose has changed, but the running app still uses the VPN's network.
        self.shell('mkdir -p usr/local/bin')
        self.stub('usr/local/bin/kiwi-stack', 'echo "$KS_DOCKER_KEEP" >> calls')
        self.stub('docker', '''
            case "$*" in
                *HostConfig.NetworkMode*app) echo 'app-id container:vpn-id true' ;;
                *HostConfig.NetworkMode*) echo "${!#}-id bridge true" ;;
                restart*) echo "$*" >> calls ;;
            esac
        ''')
        self.shell('''. ./lib.sh
            KS_STACK_RUNTIME=docker KS_STACK_DIR=$PWD KS_STACK_PREFIX=kn
            KS_STACK_SERVICES=(vpn app web) KS_STACK_LEASED=()
            KS_IMAGES_WAITING=(app) KS_KEPT=(app)
            touch docker-compose.yml
            printf '%s\\n' vpn web > "$KS_PENDING"
            ks_docker_up
        ''')
        keep, *calls = (self.home / 'calls').read_text().splitlines()
        self.assertEqual(set(keep.split()), {'app', 'vpn'})
        self.assertEqual(calls, ['restart web'])
        self.assertEqual((self.settings.parent / 'restart-pending').read_text(), 'vpn\n')

    def test_docker_up_during_a_backup(self):
        """compose cannot start a container a backup has paused: waited for, and a start that met one is tried again."""
        self.stack('docker', 'STACK_SERVICES="kn-app kn-db"\n')
        self.stub('systemctl', '')
        self.stub('pgrep', '[[ -e backup && $* == *kiwi/backup.sh ]]')
        self.stub('docker', '''
            case "$*" in
                "ps --filter status=paused "*) echo look >> calls; echo other; [[ ! -s paused ]] || { echo kn-db; sed -i 1d paused; } ;;
                "compose "*" up "*) echo up >> calls; [[ ! -s refuse ]] || { sed -i 1d refuse; exit 1; } ;;
            esac
        ''')
        def calls(before, rc=0):
            out = self.shell(f'touch docker-compose.yml; rm -f calls backup paused refuse; {before}; KS_THAW_POLL=0 ./kiwi-stack up', rc)
            self.assertEqual('until it is done' in out, 'paused' in before)
            return (self.home / 'calls').read_text().split()
        self.assertEqual(calls('touch backup; printf "1\n2\n" > paused'), ['look', 'look', 'look', 'up'])
        self.assertEqual(calls('touch backup; echo 1 > refuse'), ['look', 'up', 'look', 'up'])
        self.assertEqual(calls('touch backup; seq 9 > refuse', 1), ['look', 'up'] * 3)
        self.assertEqual(calls('echo 1 > refuse', 1), ['up'])       # (no backup: as before, once)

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
        # (what takes its place is on the disk first, on the way back too: a power cut must not leave an empty one)
        self.stub('sync', 'echo "synced $(cat "${!#}")" >> calls')
        self.stub('mv', 'if [[ ${!#} == */daemon.json ]]; then echo "in place $(cat "${@: -2:1}")" >> calls; fi; exec /usr/bin/mv "$@"')
        self.assertIn('reload', self.shell('touch refuse near; ./kiwi-stack cache-near'))
        self.assertEqual(daemon.read_bytes(), previous)
        steps = [line for line in calls.read_text().splitlines() if 'registry-mirrors' in line or 'reload' in line]
        new, before = ('{"registry-mirrors":["https://%smirror.home:5000"]}' % near for near in ('cache.home", "https://', ''))
        self.assertEqual(steps[-5:], ['synced ' + new, 'in place ' + new, 'reload docker.service', 'synced ' + before, 'in place ' + before])
        (self.home / 'sync').unlink()
        (self.home / 'mv').unlink()
        calls.write_text('reload docker.service\n' * 3)
        daemon.write_text('{"debug":false}\n')
        self.assertIn('daemon.json', self.shell('touch near; ./kiwi-stack cache-near'))
        self.assertEqual(daemon.read_text(), '{"debug":false}\n')
        self.assertEqual(calls.read_text().splitlines(), ['reload docker.service'] * 3)

    def test_docker_preflight(self):
        self.stub('docker', '''
            if [[ $1 == image ]]; then [[ $* == "image inspect nginx:1" && ! -e missing ]]; exit; fi
            echo "$*" >> calls
            for arg; do
                if [[ $arg == *:*/etc/nginx/acme ]]; then ls "${arg%%:*}" >> calls; touch "${arg%%:*}/stand-in"; fi
            done
            for arg; do
                if [[ $arg == */new/kn-nginx/nginx.conf:*/nginx.conf:ro ]]; then
                    cat "${arg%%:*}" >> calls
                    grep -q bad "${arg%%:*}" && { echo "nginx: unknown directive"; exit 1; }
                fi
            done
        ''')
        self.shell('''
            mkdir -p stack/kn-nginx/{acme,certs/a.example} bundle/kn-nginx run
            echo good > stack/kn-nginx/nginx.conf
            echo bad > bundle/kn-nginx/nginx.conf
            cat > bundle/docker-compose.yml <<EOF
services:
  kn-nginx:
    image: "nginx:1"
    volumes:
    - "./kn-nginx/nginx.conf:/etc/nginx/nginx.conf:ro"
    - $PWD/stack/kn-nginx/acme:/acme:z
    - $PWD/stack/kn-nginx/certs:$PWD/etc/nginx/acme:z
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
        # start.sh's stand-in for a name without a certificate goes into a copy
        self.assertEqual([p.name for p in (self.home / 'stack/kn-nginx/certs').iterdir()], ['a.example'])
        self.assertNotIn('data:/data', calls.read_text())
        self.assertIn('--add-host app.home:10.1.0.5 --entrypoint sh nginx:1 -c nginx -t\na.example\nbad', calls.read_text())
        self.assertEqual((self.home / 'stack/kn-nginx/nginx.conf').read_text(), 'good\n')
        self.assertFalse(list((self.home / 'run').iterdir()))
        # no room for the copy: the apply goes on, and nothing of the keys stays behind
        self.stub('cp', 'exit 1')
        self.assertIn('no room', self.shell(check))
        self.assertFalse(list((self.home / 'run').iterdir()))
        (self.home / 'cp').unlink()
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
        self.assertIn('--entrypoint nginx nginx:1 -t\na.example\nembedded', calls.read_text())

    def test_a_preflight_that_ends_early_leaves_nothing(self):
        """Its copy holds the certificates"""
        self.stub('podman', '''if [[ $1 == run ]]; then
            ls run >> seen
            [[ -z $APPLY ]] || kill -TERM $APPLY
        fi''')
        self.stub('timeout', 'shift; exec "$@"')
        self.shell('''
            mkdir -p quadlets app stack/app installed run/kiwi-preflight.killed
            echo key > app/privkey.pem
            printf 'Image=app\\nVolume=%s/stack/app/privkey.pem:/key:ro\\nVolume=%s/stack/app/more:/more:ro\\n' "$PWD" "$PWD" > quadlets/kn-app.container
        ''')
        check = '''. ./lib.sh
            KS_STACK_DIR=$PWD/stack KS_BUNDLE_DIR=$PWD KS_PREFLIGHT_DIR=$PWD/run KS_QUADLET_DIR=$PWD/installed
            KS_STACK_FILES=(app/privkey.pem:0600 app/more/a:0644) KS_STACK_CHECKS=("kn-app|check") KS_WG_SCRIPT=
            ks_wg_preflight() { :; }
            trap 'echo the end of the apply' EXIT
        '''
        run = self.home / 'run'
        self.shell(check + 'KS_STACK_CHECKS=(); ks_stack_preflight')         # (of a run that was killed: any later one)
        self.assertEqual(list(run.iterdir()), [])
        # a file that cannot be copied, and an end from outside. The trap of the apply itself stays
        self.env['APPLY'] = ''
        self.assertIn('the end of the apply', self.shell(check + 'ks_stack_preflight', 1))
        self.assertEqual(list(run.iterdir()), [])
        self.shell('mkdir app/more; echo a > app/more/a')
        self.assertIn('the end of the apply', self.shell(check + 'export APPLY=$$; ks_stack_preflight', -15))
        self.assertRegex((self.home / 'seen').read_text(), r'^kiwi-preflight\.\w+\n$')
        for _ in range(50):         # (the question goes on without the apply, and cleans up at its end)
            if list(run.iterdir()):
                time.sleep(0.1)
        self.assertEqual(list(run.iterdir()), [])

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

    def docker_tight(self):
        self.stack('docker', 'STACK_SERVICES="a twin b peer c"\n')
        (self.home / 'docker-compose.yml').write_text(
            'services:\n  b:\n    depends_on: [a]\n  peer:\n    network_mode: "service:a"\n  c:\n    image: "c:1"\n')
        self.shell('mkdir run kiwi; for s in a twin b peer a:1 b:1 c:1; do echo old > "$s"; done')
        self.stub('kiwi/backup.sh', 'echo backup >> calls; [[ ! -e refuse ]]')
        self.stub('df', '[[ ${!#} == /images ]] && echo "75%"')
        self.stub('systemd-run', 'echo retry >> calls')
        self.stub('sleep', ':')
        self.stub('docker', r'''
            case "$1 $2" in
                "info --format") echo /images ;;
                "inspect -f") case $4 in
                    peer) echo "${PEER:-running}" ;;
                    a) echo "${APP:-running}" ;;
                    *) echo running ;;
                esac ;;
                "container inspect")
                    [[ $5 != c ]] || exit 1   # This one sleeps and has no container.
                    name=$5; ref=$name:1
                    case $name in twin) ref=a:1 ;; peer) ref=b:1 ;; esac
                    case $4 in
                        *State.Status*) echo "running|healthy||$name|100||"
                            [[ $(cat "$name") != new ]] || echo "checked $name" >> calls ;;
                        *Config.Image*) echo "sha256:$(cat "$name")|$ref|true" ;;
                        *) echo "sha256:$(cat "$name")" ;;
                    esac ;;
                "image inspect") echo "sha256:$(cat "$5")" ;;
                "tag "*) echo "$2" > "$3" ;;
                "compose --file")
                    case $4 in
                        config) printf '%s\n' a:1 a:1 b:1 c:1 ;;
                        pull) if [[ $# == 4 ]]; then echo "limit $COMPOSE_PARALLEL_LIMIT" >> calls; exit 0; fi
                            echo "pull $5" >> calls
                            if [[ $5 == b && -e offline ]]; then echo "connection refused"; exit 1; fi
                            echo new > "$5:1" ;;
                        up) echo "up ${*:5}" >> calls
                            for name in "${@:5}"; do
                                case "$name" in a|twin) cp a:1 "$name" ;; b|peer) cp b:1 "$name" ;; esac
                            done ;;
                    esac ;;
            esac
        ''')
        return self.home / 'calls'

    def test_docker_tight_leased_backup(self):
        calls = self.docker_tight()
        self.stack('docker', 'STACK_SERVICES="a twin b peer c"\nSTACK_LEASED=twin\n')
        self.env['APP'] = 'exited'
        self.shell('touch refuse; ./kiwi-stack update', 1)
        self.assertEqual(calls.read_text().splitlines(), ['pull a', 'backup'])
        self.assertEqual((self.home / 'a:1').read_text(), 'old\n')
        self.shell('rm refuse; : > calls; ./kiwi-stack update')
        log = calls.read_text().splitlines()
        self.assertEqual(log[:3], ['pull a', 'backup', 'pull b'])
        self.assertEqual(log.count('backup'), 1)
        self.assertEqual([line for line in log if line.startswith('up ')], ['up --detach --no-deps --pull never b peer'])

    def test_docker_tight_update(self):
        calls = self.docker_tight()
        self.shell('touch refuse; ./kiwi-stack update', 1)
        self.assertEqual(calls.read_text().splitlines(), ['pull a', 'backup'])
        self.assertEqual((self.home / 'a:1').read_text(), 'old\n')
        result = self.shell('rm refuse; touch offline; : > calls; ./kiwi-stack update', 75)
        self.assertIn('images: a:1=new b:1=network c:1=network', result)
        log = calls.read_text().splitlines()
        self.assertEqual(log[:2], ['pull a', 'backup'])
        self.assertEqual(log[2], 'up --detach --no-deps --pull never a twin peer')
        self.assertLess(log.index('checked twin'), log.index('pull b'))
        self.assertEqual(log.count('pull a'), 1)
        self.assertEqual(log.count('retry'), 1)
        self.assertEqual((self.home / 'b').read_text(), 'old\n')
        result = self.shell('rm offline; : > calls; ./kiwi-stack update')
        self.assertIn('images: a:1=current b:1=new c:1=current', result)
        self.assertEqual(calls.read_text().count('backup'), 1)
        self.assertIn('up --detach --no-deps --pull never b peer', calls.read_text())
        self.assertIn('pull c', calls.read_text())
        self.assertEqual(calls.read_text().count('up --detach'), 1)
        self.shell(': > calls; ./kiwi-stack update')
        self.assertNotRegex(calls.read_text(), 'backup|up ')
        for state in ('paused', 'restarting', 'exited', 'missing'):
            with self.subTest(state=state):
                self.shell(f'echo old > a; : > calls; PEER={state} ./kiwi-stack update')
                batch = next(line for line in calls.read_text().splitlines() if line.startswith('up '))
                expected = 'a peer' if state in ('paused', 'restarting') else 'a'
                self.assertEqual(batch, 'up --detach --no-deps --pull never ' + expected)
        # Without a known service name, let Compose choose the services but keep the pulls serial.
        self.shell(': > calls; : > docker-compose.yml; ./kiwi-stack update')
        self.assertIn('limit 1', calls.read_text())
        self.assertNotRegex(calls.read_text(), 'backup|up ')
        self.assertIn('Docker updates one image at a time', ' '.join(USAGE.split()))

    def test_docker_earlier_image(self):
        self.stack('docker', 'STACK_SERVICES="kn-app kn-other"\n')
        self.stub('sleep', ':')
        self.stub('docker', '''
            case "$*" in
                "info "*) exit 1 ;;
                "pull "*) if [[ -e online ]]; then echo sha256:new > local-image
                          else echo "no space left on device" >&2; exit 1; fi ;;
                "container inspect "*'{{.Config.Image}}'*) if [[ $4 == *'{{.Image}}'* ]]; then printf 'sha256:old '; fi; echo app:1 ;;
                "image inspect "*) cat local-image ;;
                "tag "*) echo "$*" >> calls; echo "$2" > local-image ;;
                *HostConfig.NetworkMode*) echo "${!#} bridge true" ;;
                "compose "*"config --services") echo kn-app; echo kn-other ;;
                "compose "*" up "*|"restart "*) echo "$*" >> calls ;;
            esac
        ''')
        self.shell('''
            mkdir -p usr/local/bin
            ln -s "$PWD/kiwi-stack" usr/local/bin/kiwi-stack
            printf 'services:\n  kn-app:\n    image: app:2\n  kn-other:\n    image: other:1\n' > docker-compose.yml
        ''')
        apply = '''. ./lib.sh
            KS_STACK_RUNTIME=docker KS_STACK_DIR=$PWD KS_STACK_PREFIX=kn KS_STACK_SERVICES=(kn-app kn-other)
            KS_STACK_IMAGES=(app:2) KS_STACK_LEASED=()
            ks_stack_pull
            ks_pull_waits
            ks_docker_up
            [[ ${#KS_PULL_MISSING[@]} == 0 ]]
            ks_images_said
        '''
        for _ in range(2):
            self.assertIn('not updated yet: app:2', self.shell(apply))
            self.assertEqual((self.settings.parent / 'pull-pending').read_text(), 'app:2\n')
        calls = (self.home / 'calls').read_text().splitlines()
        self.assertEqual(calls[0], 'tag sha256:old app:2')
        self.assertEqual(len(calls), 3)
        for line in calls[1:]:
            self.assertNotIn('kn-app', line)
            self.assertIn('kn-other', line)
        self.assertIn('images: app:2=new', self.shell('touch online; ' + apply))
        self.assertEqual((self.home / 'local-image').read_text(), 'sha256:new\n')
        self.assertTrue((self.home / 'calls').read_text().splitlines()[-1].endswith('up --detach --remove-orphans'))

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

    def test_docker_up_sets_mesh_route(self):
        self.stack('docker', 'STACK_MESH_SUBNET=10.8.0.0/16\nSTACK_MESH_VIA=172.18.0.4\n')
        self.stub('ip', 'echo "$*" >> calls')
        self.stub('docker', 'if [[ $1 == compose && $4 == up ]]; then echo up >> calls; fi')
        self.shell('touch docker-compose.yml; ./kiwi-stack up')
        self.assertEqual((self.home / 'calls').read_text().splitlines(),
                         ['up', 'route replace 10.8.0.0/16 via 172.18.0.4'])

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

    def test_agent_held(self):
        self.stack('podman')
        self.stub('podman', ':')
        self.stub('systemctl', 'echo "$*" >> calls')
        self.shell('''mkdir run; echo kn-app > etc/kiwi-server/restart-pending
            export KIWI_AGENT_RUN=$PWD/run KS_APPLY_LOCK_WAIT=0
            exec 7>"$KIWI_AGENT_RUN/kiwi-apply.lock" && flock -n 7
            ./kiwi-stack held
            if flock -n run/kiwi-apply.lock true; then exit 1; fi
        ''')
        self.assertIn('restart kn-app.service', (self.home / 'calls').read_text())
        self.stub('flock', 'echo "$*" > wait; exit 1')
        for wait in ('', '900'):
            self.shell(f'KS_APPLY_LOCK_WAIT={wait} ./kiwi-stack held', 75)
            self.assertEqual((self.home / 'wait').read_text(), '-w 60 8\n')

    def test_queue(self):
        self.stack('podman', 'STACK_UNITS="kn-backup.timer kn-backup.service kn-mesh.service"\nSTACK_SERVICES="a db other kn-tang-home idle"\n')
        directory = self.settings.parent
        pending, backups = (directory / (name + '-pending') for name in ('restart', 'backup'))
        pending.write_text('a\ndb\nother\nkn-tang-home\nidle\n')
        backups.write_text('app a db\nnext other\n')
        self.stub('systemctl', 'echo "$*" >> calls; [[ $2 != db.service ]]')
        self.stub('podman', 'exit 0')
        self.shell('mkdir -p etc/kiwi/rings-stopped run/kiwi-stack/sleeping kiwi/backup; '
                   'touch etc/kiwi/rings-stopped/home run/kiwi-stack/sleeping/idle kiwi/backup/last-success')
        with subprocess.Popen(['flock', 'run/kiwi-apply.lock', 'sh', '-c', 'echo ready; read done'],
                              cwd=self.home, stdin=subprocess.PIPE, stdout=subprocess.PIPE) as other:
            self.assertEqual(other.stdout.readline(), b'ready\n')
            self.shell('KS_APPLY_LOCK_WAIT=0 ./kiwi-stack held', 75)
            other.communicate(timeout=5)
        self.shell('./kiwi-stack held', 1)
        self.assertEqual(pending.read_text(), 'a\ndb\nother\n')
        self.assertEqual(backups.read_text(), 'app a db\nnext other\n')
        self.assertFalse((self.home / 'calls').exists())
        self.stub('kiwi/backup.sh', '[[ ! -e /proc/$$/fd/8 ]]')
        self.stub('sync', 'echo "sync: error syncing: No space left on device" >&2; exit 1')
        self.shell('./kiwi-stack held', 1)
        self.assertEqual(pending.read_text(), 'a\ndb\nother\n')
        self.assertEqual(backups.read_text(), 'app a db\nnext other\n')
        (self.home / 'sync').unlink()
        self.shell('./kiwi-stack held', 1)
        self.assertEqual(pending.read_text(), 'db\n')
        self.assertEqual(backups.read_text(), 'app a db\n')
        self.stub('systemctl', 'if [[ $1 == show ]]; then echo kiwi-stack.service; else echo "$*" >> calls; fi')
        self.shell('./kiwi-stack held')
        self.assertFalse(pending.exists() or backups.exists())
        self.assertEqual([x for x in (self.home / 'calls').read_text().splitlines() if x.startswith('restart')][-2:], ['restart db.service', 'restart --no-block kn-backup.timer'])

    def test_missing_backup_apply(self):
        self.stack('docker', 'STACK_UNITS="kn-backup.timer"\n')
        setup = '. ./lib.sh; KS_STACK_DIR=$PWD KS_STACK_RUNTIME=docker; '
        self.assertIn('no backup before the new versions', self.shell(setup + 'ks_stack_backup_first'))
        self.shell(setup + 'KIWI_UPDATE_NO_BACKUP=1 ks_stack_backup_first')
        self.settings.unlink()
        self.shell(setup + 'KS_STACK_UNITS=(kn-backup.timer); ks_stack_backup_first')

    def test_sync(self):
        self.shell('''. ./lib.sh
            sync() { echo "sync: $2: $failure" >&2; return 1; }
            echo old > live; echo new > tmp
            for failure in "No space left on device" "Input/output error"; do
                if ks_replace tmp live; then exit 1; fi
                [[ $(cat live) == old ]]
            done
            failure="Invalid argument"
            ks_replace tmp live
            [[ $(cat live) == new ]]
            if ks_replace absent live; then exit 1; fi
        ''')

    def test_rollback_notes(self):
        self.stack('podman')
        self.stub('awk', '''if [[ $* == *'!= n'* ]]; then echo partial; exit 1; fi
exec /usr/bin/awk "$@"''')
        notes = 'a ref new old date back\nb ref2 new old date kept\n'
        self.shell('mkdir -p var/lib/kiwi-server; echo -n "' + notes + '" > var/lib/kiwi-server/update-went-back')
        for command in ('went_back_drop a', 'note_write a r x y kept why'):
            self.shell("""eval "$(sed -n '/^[rs][ey][a-z]*_file() {/,/^}/p; /^WENT_BACK=/,/^remember_images() {/p' kiwi-stack | sed '$d')"
""" + command, 1)
            self.assertEqual((self.home / 'var/lib/kiwi-server/update-went-back').read_text(), notes)

    def test_docker_updates_off(self):
        self.stack('docker', 'STACK_AUTO_UPDATE=off\n')
        (self.home / 'kiwi').mkdir()
        self.stub('kiwi/backup.sh', 'echo backup >> calls')
        self.stub('docker', 'echo "$*" >> calls')
        self.stub('systemctl', 'echo "$*" >> calls')
        result = self.shell('mkdir run; touch calls; ./kiwi-stack update')
        self.assertNotRegex((self.home / 'calls').read_text(), r'\b(backup|pull|up|restart)\b')
        message = 'Automatic updates are off. Docker skips the pull, backup and restarts.'
        self.assertIn(message, result)
        self.assertIn(message, ' '.join(USAGE.split()))

    def test_backup_changes_settings(self):
        self.stack('podman')
        (self.home / 'kiwi').mkdir()
        self.stub('kiwi/backup.sh', '''echo backup >> calls
echo STACK_AUTO_UPDATE=off >> etc/kiwi-server/stack.env
touch -d "1 minute ago" etc/kiwi-server/stack.env''')
        self.stub('podman', 'if [[ $* == *--dry-run* ]]; then echo "kn-app.service app:1 pending"; else echo "$*" >> calls; fi')
        self.shell('./kiwi-stack update')
        self.assertEqual((self.home / 'calls').read_text(), 'backup\n')

    def test_renamed_profile(self):
        profile = self.home / '10-kiwi-static.nmconnection'
        profile.write_text('good\n')
        self.stub('nmcli', f'''echo "$*" >> calls
case $* in
    *GENERAL.CONNECTION*) echo kiwi-static ;;
    *NAME,FILENAME*) echo kiwi-static:{profile} ;;
    *modify*) echo bad > "{profile}" ;;
esac''')
        self.stub('ip', '''case $* in
    *route*) echo "default via 192.168.1.1 dev eth0" ;;
    *addr*) echo "2: eth0 inet 192.168.1.30/24" ;;
    "neigh del"*) touch flushed ;;
    "neigh show"*) [[ -e flushed ]] || echo "192.168.1.1 lladdr aa:bb:cc:dd:ee:ff STALE" ;;
esac''')
        self.stub('sleep', ':')
        self.shell('./kiwi-stack address 192.168.1.30/24 192.168.1.1', 4)
        self.assertEqual(profile.read_text(), 'good\n')
        self.assertNotIn('delete', (self.home / 'calls').read_text())

    def test_missing_admin(self):
        self.assertEqual(self.shell(""". ./lib.sh
            KS_STACK=1 KS_STACK_USER=app KS_STACK_RUNTIME=docker
            ks_stack_snapshot() { :; }; ks_took() { :; }; ks_ensure_user() { :; }; ks_ensure_docker() { :; }
            ks_add_to_group() { echo "$*"; }; ks_app_tools() { exit 0; }
            ks_stack_apply
        """).strip(), "app docker")

    def test_timer_services(self):
        self.stub('systemctl', 'echo "$*" >> calls; if [[ $1 == show ]]; then echo kiwi-stack.service; fi')
        self.stub('podman', ':')
        self.stub('systemd-run', ':')
        self.stack('podman', 'STACK_SERVICES=\nSTACK_UNITS="backup.timer backup.service"\n')
        self.shell('./kiwi-stack stop')
        self.assertNotIn('stop', (self.home / 'calls').read_text().splitlines())
        self.assertTrue((self.home / 'run/kiwi-stack/stopped').exists())
        self.shell('''. ./lib.sh
            KS_STACK_MODULES=(vpn) KS_STACK_VPN_CONTAINER=vpn KS_ROLE=node KS_STACK_RUNTIME=podman
            KS_ROLE_DAILY_VPN_RESTART=03:00 KS_ROLE_WEEKLY_UPDATE=Sun KS_STACK_DIR=$PWD KS_STACK_PREFIX=kn
            ks_unit() { cat > "$1"; }; ks_timer() { cat >/dev/null; }; ks_enable() { :; }
            ks_stack_units
            for u in kiwi-stack-{vpn-restart,update}.service; do
                if grep -qx Requisite=kiwi-stack.service "$u"; then exit 1; fi
                grep -q '^ConditionPathExists=!.*stopped$' "$u"
            done
        ''')
        self.shell('./kiwi-stack start')
        self.assertFalse((self.home / 'run/kiwi-stack/stopped').exists())
        self.assertNotIn('start backup.service', (self.home / 'calls').read_text())
        self.assertNotIn('restart --no-block backup.service', (self.home / 'calls').read_text())

    def test_preflight_directory(self):
        self.shell('''. ./lib.sh
            KS_STACK_DIR=$PWD/stack KS_BUNDLE_DIR=$PWD KS_PREFLIGHT_DIR=$PWD KS_QUADLET_DIR=$PWD/installed
            KS_STACK_FILES=(app/conf/site:0644)
            mkdir -p app/conf quadlets stack/app/conf installed
            echo old > stack/app/conf/site; echo new > app/conf/site
            echo "Image=web
Volume=$PWD/stack/app:/etc/app:ro" > quadlets/web.container
            cp quadlets/web.container installed
            podman() { :; }
            timeout() { for arg; do case $arg in *:/etc/app/conf/site:ro) cat "${arg%%:*}" > checked ;; esac; done; }
            ks_preflight_one web check
            [[ $(cat checked) == new && $(cat stack/app/conf/site) == old ]]
        ''')

    def test_names_and_dns(self):
        self.shell(r'''. ./lib.sh
            mkdir -p etc/systemd/resolved.conf.d run/systemd/resolve
            ln -s "$PWD/run/systemd/resolve/resolv.conf" "$KS_RESOLV_CONF"
            if ks_names_in_path; then exit 1; fi
            KS_OS=debian KS_STACK_NO_RESOLVED_STUB=1
            systemctl() { [[ $1 != restart ]]; }
            ks_apt() { [[ $1 == libnss-resolve ]]; echo 'hosts: files resolve dns' > "$KS_NSSWITCH"; }
            ks_names_resolved; grep -q resolve "$KS_NSSWITCH"
            echo before > "$KS_NAMES_CONF"; KS_STACK_NAMES_ASK='home - 10.1.1.1'
            chown() { :; }
            if ks_names_ask; then exit 1; fi
            [[ $(cat "$KS_NAMES_CONF") == before ]]
            sync() { echo "Input/output error" >&2; return 1; }
            if ks_write "$KS_NAMES_CONF" <<<after; then exit 1; fi
            [[ $(cat "$KS_NAMES_CONF") == before ]]
            unset -f sync
            printf 'AddHost=one:fd00::1\n' > a.container; echo localhost > hosts
            podman() { echo hosts; }
            [[ $(ks_names_of a.container) == 'one ' ]]
            ks_stack_names_live a.container; grep -qx $'fd00::1\tone' hosts
        ''')

    def test_ready_and_lease(self):
        calls = self.home / 'calls'
        self.stub('systemctl', 'echo "$*" >> calls; [[ $1 != start || ! -e fail ]]')
        self.stub('docker', 'echo "${*:4}" >> calls; [[ $* != *" up "* || ! -e fail ]]')
        for runtime in ('docker', 'podman'):
            self.stack(runtime, 'STACK_READY="kn-spare kn-spare-db"\nSTACK_LEASED="kn-app kn-app-db"\n')
            for verb, name, profile in [('ready', 'kn-spare', 'kiwi-ready'), ('lease', 'kn-app', 'kiwi-leased')]:
                with self.subTest(runtime=runtime, verb=verb):
                    calls.write_text('')
                    self.shell(f'./kiwi-stack {verb} start unknown', 1)
                    self.shell(f'./kiwi-stack {verb} start {name}-db unknown')
                    self.shell(f'./kiwi-stack {verb} stop')
                    if runtime == 'podman':
                        expected = ['daemon-reload'] if verb == 'ready' else []
                        expected += [f'start {name}-db.service', f'stop {name}.service', f'stop {name}-db.service']
                    else:
                        expected = [f'--profile {profile} up --detach {name}-db', f'--profile {profile} stop {name} {name}-db']
                    self.assertEqual(calls.read_text().splitlines(), expected)
                    self.shell(f'touch fail; ./kiwi-stack {verb} start', 1)
                    (self.home / 'fail').unlink()

    def test_proxy_workers(self):
        conf = self.home / 'kn-nginx/nginx.conf'
        conf.parent.mkdir()
        conf.with_name('nginx-ready.conf').write_text('new\n')
        for runtime in ('docker', 'podman'):
            self.stack(runtime, 'STACK_READY=spare\nSTACK_LEASED=app\n')
            self.stub(runtime, '''
                case "$*" in
                    "exec kn-nginx sh -c "*) cat worker ;;
                    "exec kn-nginx nginx -t") cat kn-nginx/nginx.conf >> checked; [[ $MODE != refuse ]] ;;
                    "exec kn-nginx nginx -s reload") echo reload >> checked; if [[ $MODE == take ]]; then echo 456 > worker; fi ;;
                esac
            ''')
            self.stub('systemctl', ':')
            for mode in ('take', 'refuse', 'unchanged'):
                with self.subTest(runtime=runtime, mode=mode):
                    conf.write_text('old\n')
                    inode = conf.stat().st_ino
                    self.env.update(MODE=mode, KS_PROXY_WAIT='0' if mode == 'unchanged' else '1')
                    self.shell('echo 123 > worker; : > checked; ./kiwi-stack lease start')
                    self.assertEqual(conf.read_text(), 'old\n')
                    result = self.shell('./kiwi-stack ready start')
                    self.assertIn('proxy answers' if mode == 'take' else 'proxy did not take', result)
                    self.assertEqual((self.home / 'checked').read_text(), 'new\n' if mode == 'refuse' else 'new\nreload\n')
                    self.assertEqual(conf.read_text(), 'new\n' if mode == 'take' else 'old\n')
                    self.assertEqual(conf.stat().st_ino, inode)

    def test_firewalls(self):
        self.shell('''. ./lib.sh
            systemctl() { :; }; docker() { :; }
            ufw() { if [[ $1 == status ]]; then echo "Status: active"; else echo "$*" >> policy; fi; }
            iptables() { echo "$*" >> policy; }
            ks_retire_docker
            [[ $(cat policy) == reload ]]
            KS_STACK_MESH_SUBNET=10.1.0.0/16
            ks_fw_list() { if [[ $3 == runtime ]]; then echo "$KS_STACK_MESH_SUBNET"; fi; }
            firewall-cmd() { echo "$*" >> rules; }
            ks_fw_trust_mesh_source
            [[ $(cat rules) == "-q --permanent --zone=trusted --add-source=10.1.0.0/16" ]]
            KS_STACK_RUNTIME=podman KS_STACK_LAN_RULES=("192.168.10.0/24 none" "192.168.20.0/24 tcp:70000,tcp:80,udp:8-2" "10.0.0.0/33 all" "256.0.0.0/16 all")
            ks_stack_subnets() { echo 172.20.0.0/24; }
            ks_lan_nft > lan
            grep -q 'ct state new ct status and dnat == 0 ip daddr 172.20.0.0/24 jump groups' lan
            grep -q 'hook forward' lan; grep -q 'tcp dport 80' lan
            if grep -Eq '70000|8-2|/33|256' lan; then exit 1; fi
            KS_LAN_FILE=$PWD/old
            echo old > old; echo sum > old.loaded
            nft() { [[ $1 != "$refuse" ]]; }
            for refuse in -c -f; do
                ks_firewall_lan 2> warning
                grep -q 'warning:.*previous rules' warning
                [[ $(cat old) == old && $(cat old.loaded) == sum && ! -e old.new ]]
            done
        ''')

    INNER = """
        . ./lib.sh
        trap 'echo "ERR trap: $BASH_COMMAND" | tee trap >&2; exit 9' ERR; set -E
        KS_STACK=1 KS_STACK_RUNTIME=$RUNTIME KS_QUADLET_DIR=$PWD/quadlets KS_STACK_DIR=$PWD/stack KS_INNER_FILE=$PWD/rules/inner.nft KS_PENDING=$PWD/pending
        KS_PODMAN_NETWORKS=$PWD/podman-networks KS_STACK_ENV=$PWD/stack.env KS_SYSTEMD_DIR=$PWD/units KS_SYS_NET=$PWD/net KS_RELOAD_MARK=$PWD/read KS_OS=debian
        mkdir -p quadlets stack units net; : > log
        ks_write() { cat > "$1.new"; cmp -s "$1.new" "$1" || { cat "$1.new" > "$1"; KS_RELOAD_DUE=1; }; rm "$1.new"; }
        systemctl() {
            case "$1" in
                is-enabled|is-active) [[ ${*: -1} != docker.service ]] || { [[ -e docker-runs ]]; return; }; [[ -e $1 ]] ;;
                enable) : > is-enabled ;;
                start) : > is-active; echo "start ${*:2}" >> log ;;
                disable) rm is-enabled is-active; echo "$*" >> log ;;
                daemon-reload) echo reload >> log ;;
            esac
        }
        ks_apt() { echo "apt $*" >> log; exit 1; }
        nft() {
            [[ ${1:-} != "${refuse:-}" ]] || return 1
            case "$1 ${2:-}" in
                "-s list") cat kernel 2>/dev/null ;;
                "-f "*) echo load >> log; grep -v '^delete' "$2" > kernel ;;
                "delete table") echo "$*" >> log; rm -f kernel ;;
            esac
        }
        # the runtime: `live` has a line for each bridge network, as the format asks for it
        runtime() {
            [[ -e live ]] || return 1
            case "$*" in
                "network ls -q --filter driver=bridge") cut -d' ' -f1 live ;;
                "network inspect --format "*) [[ "${*:5}" == "$(cut -d' ' -f1 live | xargs)" ]] && cat live ;;
                *) return 1 ;;
            esac
        }
        podman() { [[ "$*" != *--format* || $4 == *'or .NetworkInterface "-"'*.Subnets* ]] && runtime "$@"; }
        docker() { [[ "$*" != *--format* || $4 == *bridge.name*.ID*.IPAM.Config* ]] && runtime "$@"; }
        did() { tr '\\n' ';' < log; : > log; }
        nets() { sed -n 's/^    ip6* daddr \\(.*\\) jump stack$/\\1/p' rules/inner.nft | xargs; }
        own() { sed -n 's/^    iifname "\\(.*\\)" accept$/\\1/p' rules/inner.nft | xargs; }
        one() { printf '%s\\n' '# kiwi-server stack - generated' '[Network]' "$@" > quadlets/stack.network; }
        """

    def inner(self, runtime, script):
        self.env['RUNTIME'] = runtime
        return self.shell(self.INNER + script)

    def test_inner_podman(self):
        self.inner('podman', """
            one NetworkName=knet-node Subnet=198.18.1.0/24 Gateway=198.18.1.1
            printf '%s\\n' '[Network]' NetworkName=mine Subnet=10.99.0.0/24 InterfaceName=apps0 > quadlets/mine.network       # a person's own
            echo 'podman podman0 10.88.0.0/16' > live
            ks_firewall_inner > said
            [[ $(did) == 'load;reload;start kiwi-inner.service;' ]]; grep -q 'closed to the machine' said
            [[ $(nets) == 198.18.1.0/24 && $(own) == 'podman* cni-podman* docker0 knet-*' ]]
            # what claims to come from the stack and comes in from outside goes too, at the first hook, and the machine itself is not outside
            [[ $(grep -c '^    ip saddr 198.18.1.0/24 jump claimed$' rules/inner.nft) == 1 && $(grep -c '^    iifname "lo" return$' rules/inner.nft) == 1 ]]
            grep -A2 '^  chain loopback {$' rules/inner.nft | grep -qx '    iifname != "lo" ip daddr 127.0.0.0/8 counter drop'
            for line in Before=network-pre.target After=nftables.service PartOf=nftables.service ReloadPropagatedFrom=nftables.service; do grep -qx "$line" units/kiwi-inner.service; done
            [[ $(grep -c "^Exec.*= *.*nft -f $KS_INNER_FILE$" units/kiwi-inner.service) == 2 ]]
            # the networks are made, a person's own too: what has only containers on it is the machine's own, and a LAN's bridge is not
            printf '%s\\n' 'podman podman0 10.88.0.0/16' 'knet-node podman1 198.18.1.0/24' 'mine apps0 10.99.0.0/24' 'lan br-lan 192.168.1.0/24' 'vms br-vms 10.98.0.0/24' > live
            mkdir -p net/{apps0/brif/veth3,br-lan/brif/{veth4,enp1s0},br-vms/brif/vnet0}
            ks_firewall_inner settled > said; [[ $(did) == 'load;' && $(nets) == 198.18.1.0/24 && $(own) == 'podman* cni-podman* docker0 knet-* apps0' ]]
            # the same again: nothing is loaded
            ks_firewall_inner > said; ks_firewall_inner settled >> said; [[ -z $(did) && ! -s said ]]
            # emptied by somebody: loaded again
            echo 'table inet kiwi_inner {' > kernel; ks_firewall_inner > said; [[ $(did) == 'load;' ]]
            # the network's IPv6 prefix comes with a later apply, and the bridge waits for the window with the subnet it had
            one NetworkName=knet-node Subnet=198.18.7.0/24 Subnet=fd00:10:0:ffff::/64 IPv6=true
            echo web > pending
            for call in '' settled; do ks_firewall_inner $call > said; [[ $(nets) == '198.18.1.0/24 198.18.7.0/24 fd00:10:0:ffff::/64' ]]; done
            [[ $(did) == 'load;' ]]
            # the window made the new bridge
            sed -i 's|198.18.1.0/24|198.18.7.0/24 fd00:10:0:ffff::/64|' live; rm pending
            ks_firewall_inner settled > said; [[ $(did) == 'load;' && $(nets) == '198.18.7.0/24 fd00:10:0:ffff::/64' ]]
            # a network of another name that waits, and a runtime that does not answer: what the rules had stays
            one Subnet=198.18.8.0/24; echo web > pending
            ks_firewall_inner settled > said; [[ $(nets) == '198.18.7.0/24 198.18.8.0/24 fd00:10:0:ffff::/64' ]]
            rm pending; mv live away
            ks_firewall_inner settled > said; [[ $(nets) == '198.18.7.0/24 198.18.8.0/24 fd00:10:0:ffff::/64' && $(own) == *' apps0' ]]
            ks_firewall_inner settled 2>&1 >/dev/null | grep -q 'podman did not say which networks it has'; ks_firewall_inner 2> warning > said; [[ ! -s warning ]]
            # (an empty note, as docker's network change leaves one: it waits too)
            sed 's|^knet-node .*|x podman1 198.18.8.0/24|' away > live; : > whole-pending
            ks_firewall_inner settled > said; [[ $(nets) == *198.18.7.0/24* ]]; rm whole-pending
            # (podman names no interface: the first subnet stays a subnet)
            one NetworkName=x; echo 'x - 198.18.8.0/24 198.18.11.0/24' > live
            ks_firewall_inner settled > said; [[ $(nets) == '198.18.11.0/24 198.18.8.0/24' && $(own) == 'podman* cni-podman* docker0 knet-*' ]]
            one Subnet=198.18.8.0/24
            # (a quadlet without a name for its network: systemd-FILE)
            sed 's|^knet-node.*|systemd-stack podman1 198.18.9.0/24|' away > live
            ks_firewall_inner settled > said; [[ $(nets) == '198.18.8.0/24 198.18.9.0/24' ]]
            # a person's own containers on an active docker
            : > docker-runs; docker() { if [[ "$*" == "network ls "* ]]; then echo b; elif [[ "$*" == *bridge.name* ]]; then echo 'systemd-stack br-ba9876543210 172.22.0.0/16'; fi; }
            ks_firewall_inner settled > said; [[ $(own) == *' br-ba9876543210' && $(nets) == '198.18.8.0/24 198.18.9.0/24' ]]; rm docker-runs
            # the stack's own bridge counts whatever else is on it
            one Subnet=198.18.8.0/24 InterfaceName=kiwi0; echo 'systemd-stack kiwi0 198.18.8.0/24' > live; mkdir -p net/kiwi0/brif/{veth5,vnet1}
            ks_firewall_inner settled > said; [[ $(own) == 'podman* cni-podman* docker0 knet-* kiwi0' ]]
            # what is no subnet is left out with a word, and the rest holds
            one NetworkName=x Subnet=198.18.8.0/24 Subnet=dead/64
            ks_firewall_inner settled 2> warning > said; grep -q 'subnet dead/64 .*skipped' warning; [[ $(nets) == 198.18.8.0/24 ]]
            """)

    def test_lan_own_networks(self):
        # Of two real network files only a person's own gets the groups' rules for what is passed on; without one there is no chain.
        self.inner('podman', """
            one NetworkName=knet-node Subnet=198.18.1.0/24 Subnet=fd00:10:0:ffff::/64
            KS_STACK_LAN_RULES=('192.168.88.0/24 tcp:443')
            [[ $(ks_stack_subnets | xargs) == '198.18.1.0/24 fd00:10:0:ffff::/64' && -z $(ks_stack_subnets own) ]]
            ks_lan_nft > lan; ! grep -q 'hook forward' lan
            printf '%s\\n' '[Network]' NetworkName=mine Subnet=10.99.0.0/24 Subnet=fd00:99::/64 > quadlets/mine.network
            [[ $(ks_stack_subnets own | xargs) == '10.99.0.0/24 fd00:99::/64' ]]
            ks_lan_nft > lan; [[ $(grep 'jump groups' lan | xargs) == 'ct state new ct status and dnat == 0 ip daddr 10.99.0.0/24 jump groups' ]]
            grep -qx '    ip saddr 198.18.1.0/24 accept' lan
            """)

    def test_inner_docker(self):
        compose = """services:
  web:
    networks:
      knet-node:
        ipv4_address: 172.20.0.5
networks:
  knet-node:
    name: knet-node
    driver_opts:
      com.docker.network.bridge.name: %s
    ipam:
      driver: default
      config:
      - subnet: '172.20.0.0/24'     # a comment
        gateway: 172.20.0.1
      - subnet: "fd00:10:0:ffff::/64"
  second:
    driver: bridge
  theirs:
    name: outside
    external: true
volumes:
  data: {}
"""
        (self.home / 'stack').mkdir()
        file = self.home / 'stack/docker-compose.yml'
        file.write_text(compose % 'kiwi0')
        # before the start the second network's subnet is not known to anybody; then docker says it, and the bridge it made for it
        self.inner('docker', """
            nameless=$(printf 'br-%s* ' 0 1 2 3 4 5 6 7 8 9 a b c d e f); nameless=${nameless% }       # (docker's own name for `second`, new each time)
            echo 'bridge docker0 172.17.0.0/16' > live
            ks_firewall_inner; [[ $(nets) == '172.20.0.0/24 fd00:10:0:ffff::/64' && $(own) == "podman* cni-podman* docker0 knet-* $nameless kiwi0" ]]
            printf '%s\\n' 'bridge docker0 172.17.0.0/16' 'knet-node kiwi0 172.20.0.0/24 fd00:10:0:ffff::/64' 'stack_second br-0123456789ab 172.21.0.0/16' 'outside br-ba9876543210 172.22.0.0/16' > live
            ks_firewall_inner settled
            [[ $(nets) == '172.20.0.0/24 172.21.0.0/16 fd00:10:0:ffff::/64' && $(own) == "podman* cni-podman* docker0 knet-* br-0123456789ab br-ba9876543210 kiwi0 $nameless" ]]
            # a person's own network on a podman beside it
            podman() { if [[ "$*" == "network ls "* ]]; then echo p; else echo 'theirs pods0 10.99.0.0/24'; fi; }
            mkdir podman-networks; ks_firewall_inner settled; [[ $(own) != *pods0* ]]; : > podman-networks/theirs.json
            ks_firewall_inner settled; [[ $(own) == *pods0* && $(nets) != *10.99* ]]
            """)
        file.write_text(compose % "'bad name; drop'")
        self.inner('docker', "echo 'bridge docker0 172.17.0.0/16' > live; ks_firewall_inner; [[ $(own) != *bad* ]]")

    def test_inner_never_stops_the_stack(self):
        self.inner('podman', """
            one Subnet=198.18.1.0/24; echo 'podman podman0 10.88.0.0/16' > live
            again() { unset KS_INNER_FAILED; rm -f said warning; ks_firewall_inner "$@" > said 2> warning; }
            for refuse in -c -f; do
                again; grep -q 'The next apply tries again' warning
                [[ ! -s said && ! -e kernel && ! -e rules/inner.nft && ! -e rules/inner.nft.new && ! -e units/kiwi-inner.service ]]
                ks_firewall_inner settled 2> warning; [[ ! -s warning ]]        # (said once)
            done
            refuse=; again; [[ -s said && ! -s warning && -e kernel ]]
            # a disk that takes nothing: the rules that are there stay
            cp rules/inner.nft before; one Subnet=198.18.2.0/24
            sync() { echo 'sync: No space left on device' >&2; return 1; }
            again; grep -q 'could not be written' warning; cmp before rules/inner.nft; [[ ! -e rules/inner.nft.new ]]
            unset -f sync
            eval "$(declare -f ks_replace | sed '1s/.*/replace_() /')"
            ks_replace() { return 1; }
            again; grep -q 'could not be written' warning; cmp before rules/inner.nft; [[ ! -e rules/inner.nft.new ]]
            ks_replace() { replace_ "$@"; mkdir -p "$2.loaded"; }               # (the sum cannot be written: the next apply loads again)
            again settled; [[ -s said && $(nets) == 198.18.2.0/24 ]]; rmdir rules/inner.nft.loaded
            ks_replace() { replace_ "$@"; }
            : > log; again; [[ $(did) == load\\;* ]]
            # the unit cannot be written, systemd does not take it
            rm units/*; eval "$(declare -f ks_write | sed '1s/.*/write_() /')"
            ks_write() { return 1; }; again; grep -q 'kiwi-inner.service could not be set up' warning
            ks_write() { write_ "$@"; }; eval "$(declare -f systemctl | sed '1s/.*/systemctl_() /')"
            systemctl() { [[ $1 != daemon-reload ]] && systemctl_ "$@"; }; again; grep -q 'kiwi-inner.service could not be set up' warning
            systemctl() { systemctl_ "$@"; }; again; [[ ! -s warning && -s units/kiwi-inner.service ]]
            # a file that cannot be read: what the rules had stays
            awk() { return 2; }; again settled; unset -f awk; grep -q 'could not be read' warning; [[ $(nets) == 198.18.2.0/24 ]]
            # no nft, and the package cannot be installed: one plain warning, also after both calls of an apply
            unset -f nft; : > log
            command() { [[ "$*" != '-v nft' ]] && builtin command "$@"; }
            again; ks_firewall_inner settled 2>> warning; [[ $(did) == 'apt nftables;' && $(wc -l < warning) == 1 && ! -s said ]]
            grep -q 'no nft on this machine' warning
            KS_STACK_ONLY=1 again; [[ -z $(did) ]]; grep -q 'no nft on this machine' warning
            """)

    def test_inner_goes_with_the_stack(self):
        for runtime in ('podman', 'docker'):
            self.inner(runtime, """
                rm -rf rules is-*
                if [[ $RUNTIME == podman ]]; then one Subnet=198.18.1.0/24
                else printf 'networks:\\n  n:\\n    ipam:\\n      config:\\n      - subnet: 198.18.1.0/24\\n' > stack/docker-compose.yml; fi
                printf 'STACK_DIR=%s\\nSTACK_RUNTIME=%s\\n' "$KS_STACK_DIR" "$RUNTIME" > stack.env
                echo 'podman podman0 10.88.0.0/16' > live
                ks_firewall_inner > said; [[ $(nets) == 198.18.1.0/24 ]]; : > log
                KS_STACK=0 KS_MARKER=$PWD/done KS_VERSION=test KS_ROLE=empty KS_HOSTNAME=here KS_TARGET=here KS_STATE_DIR=$PWD KS_LOG=$PWD/role.log
                unset KS_STACK_DIR KS_STACK_RUNTIME
                for f in ks_log_open ks_seed_ours ks_silence ks_wait_dns ks_base ks_role_apply ks_post_script ks_stack_waits ks_drop_script ks_detect_os; do eval "$f() { :; }"; done
                # a role without a stack, and the old one's files are still here with what runs from them: its network stays closed
                (ks_role_locked --force) > said 2>&1; [[ -e rules/inner.nft && -e kernel && $(nets) == 198.18.1.0/24 ]]
                rm -f quadlets/* stack/*; : > log
                (ks_role_locked --force) > said 2>&1
                [[ $(did) == 'delete table inet kiwi_inner;disable -q --now kiwi-inner.service;reload;' ]]
                [[ ! -e kernel && -z $(ls rules; ls units) ]]
                (ks_role_locked --force) > said 2>&1; [[ ! -s log ]]
                """)

    def test_directory_permissions(self):
        self.shell('''. ./lib.sh
            mkdir -p app target; ln -s "$PWD/target" app/files
            KS_STACK_DIRS=(app/files) KS_STACK_FILES=(app/files/key:0600)
            chown() { touch changed; }; chmod() { touch changed; }
            stat() { [[ $* == "-c %u -- $PWD/app/files" ]] || exit 1; echo "$owner"; }
            owner=1000
            if (ks_stack_folders "$PWD" kiwi); then exit 1; fi
            [[ ! -e changed ]]
            owner=0
            ks_stack_folders "$PWD" kiwi
            [[ -e changed ]]
            unset -f stat
            mkdir names; echo old > names/a; echo other > names/b; touch names/.b.kiwi-new
            sync() { echo "$*" >> synced; }
            ks_names_reread "$PWD/names/a"
            [[ -f names/.b.kiwi-new && $(cat names/b) == other ]]
            grep -q '/names/.b[.]' synced
        ''')

    def test_docker_cache_and_apt(self):
        self.stub('ip', 'echo "default via 192.168.1.1 dev eth0"')
        self.stub('curl', '[[ -f near && $* == *cache.site:443:192.168.1.3* ]] && echo 200')
        self.stub('timeout', '[[ $* == *"/dev/tcp/192.168.1.3/3142"* ]]')
        self.stub('dockerd', '[[ $1 == --validate ]]')
        self.stub('systemctl', '[[ $* == "reload docker.service" ]]')
        self.shell('''. ./lib.sh
            KS_STACK_RUNTIME=docker KS_OS=debian KS_ROLE_CACHE_AT=("cache.site 192.168.1.3")
            declare -A KS_ROLE_REGISTRY_MIRRORS=([docker.io]="https://cache.site/")
            chown() { :; }
            ks_local_cache
            grep -q cache-near etc/systemd/system/apt-daily.service.d/60-kiwi-cache.conf
            KS_ROLE_APT_PROXY=http://cache.site:3142
            ks_local_cache
            touch near
        ''')
        daemon = self.home / 'etc/docker/daemon.json'
        proxy = 'usr/local/bin/kiwi-apt-proxy http://deb.debian.org/debian'
        self.shell('./kiwi-stack cache-near')
        self.assertEqual(self.shell(proxy), 'http://192.168.1.3:3142\n')
        self.assertEqual(json.loads(daemon.read_text()), {'registry-mirrors': ['https://cache.site']})
        self.shell('rm near; ./kiwi-stack cache-near')
        self.assertEqual(self.shell(proxy), 'DIRECT\n')
        self.assertFalse(daemon.exists())
        self.assertIn('https://cache.site/', REFERENCE)

    def test_cache(self):
        self.stack('docker')
        self.shell('''. ./lib.sh
            KS_STACK_RUNTIME=docker KS_ROLE_APT_PROXY=http://cache.site:3142 KS_ROLE_CACHE_AT=("cache.site 192.168.1.3" "cache.other 192.168.1.4")
            chown() { :; }; ks_apt_proxy() { :; }
            ks_local_cache
            grep -qx "# cache cache.site 192.168.1.3" "$KS_MIRRORS_FULL"
            if grep -q cache.other "$KS_MIRRORS_FULL"; then exit 1; fi
            grep -q cache-near etc/systemd/system/apt-daily.service.d/60-kiwi-cache.conf
            mkdir -p usr/local/bin; cp kiwi-stack usr/local/bin/
            ks_cache_near
            grep -q "cache.site" var/lib/kiwi-stack/cache-near
        ''')
        self.stub('sync', 'echo "sync: error syncing: No space left on device" >&2; exit 1')
        self.shell('echo old > var/lib/kiwi-stack/cache-near; ./kiwi-stack cache-near', 1)
        self.assertEqual((self.home / 'var/lib/kiwi-stack/cache-near').read_text(), 'old\n')

    def test_update_cache_order(self):
        self.stack('podman')
        (self.home / 'usr/local/bin').mkdir(parents=True)
        self.stub('usr/local/bin/kiwi-stack', 'echo "$1" >> calls')
        self.stub('podman', 'echo "$1" >> calls')
        self.shell('mkdir run; ./kiwi-stack update')
        self.assertEqual((self.home / 'calls').read_text().splitlines()[0], 'cache-near')
        self.stub('podman', """if [[ $* == *--dry-run* ]]; then
    echo STACK_AUTO_UPDATE=off >> etc/kiwi-server/stack.env
    echo 'kn-app.service app:1 pending'
else touch updated; fi""")
        self.shell('./kiwi-stack update')
        self.assertFalse((self.home / 'updated').exists())

    def test_mesh_clock_and_routes(self):
        self.shell('''. ./lib.sh
            KS_STACK_MODULES=(mesh) KS_STACK_RUNTIME=docker KS_STACK_KMODS=() KS_STACK_SYSCTL=()
            ks_resolved_setup() { :; }; chown() { :; }
            systemctl() { [[ $* == "is-enabled -q chrony.service" || $1 == cat ]]; }
            ks_unit() { cat > waiter; }; ks_enable() { echo "$1" > enabled; }
            ks_stack_host_prep
            grep -q 'ManageForeignRoutes=no' etc/systemd/networkd.conf.d/50-kiwi-stack.conf
            ks_time_sync_at_boot
            [[ $(cat enabled) == chrony-wait.service ]]
            KS_STACK_VPN_CONTAINER=vpn KS_STACK_MODULES=()
            ks_time_sync_at_boot
            grep -q waitsync waiter
            KS_STACK_NTP=(10.1.1.1)
            systemctl() { [[ $* == "cat systemd-timesyncd.service" ]]; }
            sync() { echo "$*" >> synced; }
            ks_time_servers
            grep -q 50-kiwi.conf synced
        ''')

    def test_clock_wait_at_boot(self):
        waiter = 'systemd-time-wait-sync'
        binary = '/usr/lib/systemd/' + waiter
        lib = self.home / 'lib.sh'
        lib.write_text(lib.read_text().replace(binary, str(self.home / waiter)))
        self.stub('systemctl', '''
            case "$*" in
                "is-enabled -q chronyd.service"|"cat chrony-wait.service"|"is-enabled -q systemd-time-wait-sync.service")
                    [[ -e chrony ]] ;;
                is-enabled*|is-active*|cat*) exit 1 ;;
                *) echo "$*" >> calls ;;
            esac
        ''')
        setup = '. ./lib.sh; chown() { :; }; '
        calls = self.home / 'calls'
        self.shell(setup + 'KS_STACK_MODULES=(mesh); ks_time_sync_at_boot')
        self.assertFalse(calls.exists())
        self.stub(waiter, 'exit 1')
        self.stub('chronyc', 'exit 1')
        self.shell(setup + 'KS_STACK_MODULES=(dns); ks_time_sync_at_boot')
        self.assertFalse(calls.exists())

        def check_wait(unit, command):
            drop = self.home / 'etc/systemd/system' / (unit + '.d/90-kiwi.conf')
            lines = drop.read_text().splitlines()
            self.assertIn('TimeoutStartSec=120', lines)
            self.assertIn('ExecStart=', lines)
            start = next(line for line in lines if line.startswith('ExecStart=/'))
            self.assertIn(command, start)
            # A timeout must leave the unit successful so the tunnel can still start.
            self.assertIn('going on', self.shell(start.split('=', 1)[1]))
            self.assertIn('enable -q ' + unit, calls.read_text().splitlines())
            self.assertIn('reset-failed ' + unit, calls.read_text().splitlines())

        self.shell(setup + 'KS_STACK_VPN_CONTAINER=kn-vpn; ks_time_sync_at_boot')
        check_wait(waiter + '.service', f'timeout 90 {self.home / waiter}')
        self.shell(setup + ': > calls; touch chrony; KS_STACK_MODULES=(mesh); ks_time_sync_at_boot')
        check_wait('chrony-wait.service', 'chronyc -h 127.0.0.1,::1 waitsync 30 0.1 0.0 3')
        self.assertIn('disable -q systemd-time-wait-sync.service', calls.read_text().splitlines())

    def test_timesyncd_servers(self):
        self.stub('systemctl', '''
            case "$*" in
                "cat systemd-timesyncd.service") ;;
                restart*) echo "$*" >> calls ;;
                *) exit 1 ;;
            esac
        ''')
        (self.home / 'etc/os-release').write_text('ID=debian\n')
        drop = self.home / 'etc/systemd/timesyncd.conf.d/50-kiwi.conf'
        setup = '. ./lib.sh; chown() { :; }; '
        self.shell(setup + 'KS_STACK_NTP=(10.8.0.1 10.8.0.2); ks_time_servers; ks_time_servers')
        self.assertEqual(drop.read_text().splitlines()[-2:], [
            '[Time]', 'NTP=10.8.0.1 10.8.0.2 0.debian.pool.ntp.org 1.debian.pool.ntp.org'])
        restart = 'restart systemd-timesyncd.service\n'
        self.assertEqual((self.home / 'calls').read_text(), restart)
        self.shell(setup + 'KS_STACK_NTP=(); ks_time_servers; ks_time_servers')
        self.assertFalse(drop.exists())
        self.assertEqual((self.home / 'calls').read_text(), restart * 2)

    def test_stack_env(self):
        self.shell(r'''. ./lib.sh
            KS_STACK_DIR="$PWD/stack files" KS_STACK_USER=app KS_STACK_PREFIX=kn KS_STACK_RUNTIME=docker KS_VERSION="kiwi-modules 1"
            KS_STACK_VPN_CONTAINER= KS_STACK_MESH_SUBNET=fd00::/64 KS_STACK_MESH_VIA=fd00::1 KS_STACK_DNS_IP="10.1.1.1 fd00::2"
            KS_STACK_NAMES_VIEW="master one" KS_STACK_NAMES_ASK="home - 10.1.1.1 fd00::2" KS_STACK_AUTO_UPDATE=
            KS_STACK_FILES=("app/a b:0644") KS_STACK_UNITS=() KS_STACK_DIRS=() KS_STACK_SERVICES=(a b) KS_STACK_MODULES=(app)
            KS_STACK_VPN_DEPENDENTS=(a b) KS_STACK_LEASED=() KS_STACK_READY=()
            for f in chown ks_stack_remember ks_stack_compare ks_stack_note_pending ks_stack_names ks_stack_preflight ks_file; do eval "$f() { :; }"; done
            ks_stack_unpack
            . "$KS_STACK_ENV"
            [[ $STACK_DIR == "$KS_STACK_DIR" && $STACK_DNS_IP == "$KS_STACK_DNS_IP" && $STACK_MESH_VIA == fd00::1 ]]
            [[ $STACK_NAMES_VIEW == "master one" && $STACK_NAMES_ASK == "$KS_STACK_NAMES_ASK" && $STACK_FILES == "app/a b" ]]
            [[ $STACK_AUTO_UPDATE == registry && -z $STACK_VPN_CONTAINER && $STACK_VPN_DEPENDENTS == "a b" ]]
            cp "$KS_STACK_ENV" before
            KS_STACK_DNS_IP='$(touch unsafe)'
            if (ks_stack_unpack); then exit 1; fi
            cmp before "$KS_STACK_ENV"
        ''')

    def test_switch_and_remove_dns(self):
        self.stack('podman', 'STACK_UNITS="old.service"\n')
        self.shell(r'''. ./lib.sh
            KS_STACK_DIR=$PWD KS_STACK_USER=app KS_STACK_PREFIX=kn KS_STACK_RUNTIME=docker KS_VERSION=1
            KS_STACK_VPN_CONTAINER= KS_STACK_MESH_SUBNET= KS_STACK_MESH_VIA= KS_STACK_FILES=() KS_STACK_UNITS=()
            KS_STACK_DIRS=() KS_STACK_SERVICES=(new) KS_STACK_MODULES=(app)
            mkdir -p "$KS_SYSTEMD_DIR" "$KS_QUADLET_DIR" etc/systemd/resolved.conf.d run/systemd/{resolved.conf.d,resolve} etc/containers/containers.conf.d
            touch "$KS_RESOLVED_OWN" "$KS_RESOLVED_STUB" run/systemd/resolved.conf.d/91-kiwi-stack-dns.conf etc/containers/containers.conf.d/50-kiwi-dns.conf
            ln -s "$PWD/run/systemd/resolve/resolv.conf" "$KS_RESOLV_CONF"
            printf 'ExecStopPost=cat\nExecStopPost=touch done\n' > "$KS_SYSTEMD_DIR/old.service"
            touch "$KS_SYSTEMD_DIR/kiwi-stack.target" "$KS_QUADLET_DIR/foreign.network"
            echo '# kiwi-server stack' | tee "$KS_QUADLET_DIR"/old.{network,container}
            systemctl() { [[ $1 != is-active || $* == *systemd-resolved* ]]; }; chown() { :; }
            ss() { cat ports; }; echo 'UNCONN 0 0 0.0.0.0:53 0.0.0.0:*' > ports     # (a Pi-hole that is made ready for another machine holds it)
            for f in ks_stack_remember ks_stack_compare ks_stack_note_pending ks_stack_names ks_stack_preflight ks_volumes_plan ks_change_stop; do eval "$f() { :; }"; done
            mkdir -p usr/local/bin; printf '#!/usr/bin/env bash\n' > usr/local/bin/kiwi-stack; chmod 755 usr/local/bin/kiwi-stack
            KS_STACK_IMAGES=(); ks_stack_unpack; ks_change_end
            [[ -f $KS_RESOLVED_OWN ]]
            ks_resolved_restore
            [[ ! -e $KS_RESOLVED_OWN && ! $KS_RESOLV_CONF -ef $KS_RESOLVED_STUB ]]
            echo 'UNCONN 0 0 127.0.0.53%lo:53 0.0.0.0:*' > ports; ks_stub_back
            [[ -e done && -e $KS_QUADLET_DIR/foreign.network && ! -e $KS_QUADLET_DIR/old.network && ! -e $KS_QUADLET_DIR/old.container ]]
            [[ ! -e $KS_SYSTEMD_DIR/kiwi-stack.target && ! -e $KS_RESOLVED_OWN && $KS_RESOLV_CONF -ef $KS_RESOLVED_STUB ]]
            [[ ! -e run/systemd/resolved.conf.d/91-kiwi-stack-dns.conf && ! -e etc/containers/containers.conf.d/50-kiwi-dns.conf ]]
            KS_STACK_SERVICES=('bad"name')
            if (ks_stack_unpack); then exit 1; fi
            grep -qx 'STACK_SERVICES="new"' "$KS_STACK_ENV"
        ''')

    def test_upstream(self):
        self.stub('ip', 'echo "default via 10.1.1.1 dev eth0"')
        self.stub('resolvectl', 'echo "$*" >> calls')
        self.stub('systemctl', ':')
        self.shell('''. ./lib.sh
            chown() { :; }
            ks_names_upstream 192.0.2.1
            mkdir -p run/systemd/resolved.conf.d
            touch run/systemd/resolved.conf.d/91-kiwi-stack-dns.conf
            : > calls; "$KS_NAMES_UPSTREAM"; [[ ! -s calls ]]
            rm run/systemd/resolved.conf.d/91-kiwi-stack-dns.conf
            "$KS_NAMES_UPSTREAM"; grep -q 192.0.2.1 calls
        ''')

class ActionsOfOthers(unittest.TestCase):
    def test_each_is_one_commit(self):
        """A tag can be moved to other code by whoever owns it; these programs see what publishes our releases."""
        for path in sorted((ROOT / '.github/workflows').iterdir()):
            for used in re.findall(r'(?m)^\s*(?:- )?uses: *([^\s#]+)', path.read_text()):
                with self.subTest(workflow=path.name, uses=used):
                    self.assertTrue(used.startswith('./') or re.search(r'@[0-9a-f]{40}$', used),
                                    'not a commit: tools of others stand as a commit, with the version beside it')
