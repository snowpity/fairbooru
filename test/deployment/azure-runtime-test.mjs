import assert from 'node:assert/strict';
import { execFileSync } from 'node:child_process';
import { copyFileSync, mkdtempSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';

const azure = fileURLToPath(new URL('../../docker/azure/', import.meta.url));

function verify(target, port, subnet) {
  const dev = target === 'dev';
  const project = 'fairbooru-' + target;
  const directory = mkdtempSync(join(tmpdir(), project + '-'));
  const files = {
    '.secrets.env': 'SECRET_KEY_BASE=app-only$#value\nFAIRBOORU_JANNY_TOKEN=app-token',
    '.postgres.secrets.env': 'POSTGRES_PASSWORD=database-only',
    '.google-workspace.secrets.env': 'GOOGLE_WORKSPACE_CLIENT_SECRET=google-only',
    '.web.secrets.env': 'AWS_ACCESS_KEY_ID=web-only\nAWS_SECRET_ACCESS_KEY=web-private',
    'release.env': [
      'FAIRBOORU_OBJECT_PREFIX=' + project,
      ...['app', 'web', 'mediaproc'].map(
        service =>
          'FAIRBOORU_' + service.toUpperCase() + '_IMAGE=' + project + '-' + service + ':sha256-' + 'a'.repeat(64),
      ),
    ].join('\n'),
  };
  try {
    copyFileSync(join(azure, target + '.env.example'), join(directory, '.env'));
    for (const [name, contents] of Object.entries(files)) writeFileSync(join(directory, name), contents + '\n');
    const config = JSON.parse(
      execFileSync('docker', [
        'compose',
        '-p',
        project,
        '--project-directory',
        directory,
        '--env-file',
        join(directory, '.env'),
        '--env-file',
        join(directory, 'release.env'),
        '-f',
        join(azure, 'compose.yml'),
        ...(dev ? ['-f', join(azure, 'development-storage.yml')] : []),
        'config',
        '--format',
        'json',
      ]),
    );
    const { services, networks } = config;
    assert.equal(networks.fairbooru.name, project + '-private');
    assert.equal(networks.fairbooru.ipam.config[0].subnet, subnet + '.0/24');
    if (dev) {
      assert.equal(networks.storage.name, 'fairbooru-dev-storage');
      assert.equal(networks.storage.external, true);
    } else assert.equal(networks.storage, undefined);

    let memory = 0;
    for (const [name, service] of Object.entries(services)) {
      const phoenix = name === 'app' || name === 'worker';
      const storage = dev && phoenix;
      assert.deepEqual(Object.keys(service.networks).sort(), storage ? ['fairbooru', 'storage'] : ['fairbooru']);
      assert.ok(service.mem_limit > 0 && service.cpus > 0 && service.healthcheck.test);
      assert.equal(Number(service.cpu_shares), dev ? 512 : 1024);
      memory += Number(service.mem_limit);
      if (name !== 'web') assert.equal(service.ports, undefined);
      if (phoenix || name === 'web' || name === 'mediaproc') assert.equal(service.pull_policy, 'never');
      const env = service.environment || {};
      assert.equal(env.POSTGRES_PASSWORD, name === 'postgres' ? 'database-only' : undefined);
      // Compose escapes literal dollar signs in rendered JSON.
      assert.equal(env.SECRET_KEY_BASE, phoenix ? 'app-only$$#value' : undefined);
      assert.equal(env.FAIRBOORU_JANNY_TOKEN, phoenix ? 'app-token' : undefined);
      assert.equal(env.GOOGLE_WORKSPACE_CLIENT_SECRET, phoenix ? 'google-only' : undefined);
      assert.equal(env.AWS_SECRET_ACCESS_KEY, name === 'web' ? 'web-private' : storage ? 'disabled' : undefined);
      if (phoenix || name === 'web') assert.equal(env.FAIRBOORU_OBJECT_PREFIX, project);
      if (phoenix) {
        assert.equal(env.FAIRBOORU_AZURE_ENVIRONMENT, dev ? 'development' : 'production');
        assert.equal(env.FAIRBOORU_ART_LEADS, 'true');
        assert.equal(env.FAIRBOORU_ART_ACCESS, 'false');
        assert.equal(env.FAIRBOORU_WORKSPACE_RELAY, 'false');
        assert.equal(env.FAIRBOORU_LOCAL_STORAGE, String(dev));
        assert.equal(env.S3_HOST, dev ? 'store' : 'storage.invalid');
      }
      if (storage) {
        const [mount] = service.volumes;
        assert.equal(mount.source, '/run/fairbooru/dev/storage');
        assert.equal(mount.target, '/run/fairbooru-storage');
        assert.equal(mount.read_only, true);
        assert.ok(!mount.bind?.create_host_path);
      } else if (['postgres', 'valkey', 'opensearch'].includes(name)) {
        assert.equal(service.volumes[0].source, join(directory, 'data', name));
        assert.ok(!service.volumes[0].bind?.create_host_path);
      } else assert.equal(service.volumes, undefined);
    }
    assert.ok(memory <= 3.25 * 1024 ** 3);
    assert.equal(services.web.ports.length, 1);
    assert.equal(services.web.ports[0].host_ip, '127.0.0.1');
    assert.equal(services.web.ports[0].published, String(port));
    assert.equal(services.web.environment.FAIRBOORU_CADDY_TRUSTED_IP, subnet + '.1/32');
  } finally {
    rmSync(directory, { recursive: true, force: true });
  }
}

verify('dev', 8091, '172.29.81');
verify('prod', 8092, '172.29.82');

// Exercise marker changes without a reload. Use HTTP and two echo backends
// inside a networkless container so the test never requests certificates.
execFileSync(
  'docker',
  [
    'run',
    '--rm',
    '-i',
    '--network',
    'none',
    '--mount',
    'type=bind,src=' + join(azure, 'Caddyfile') + ',dst=/etc/caddy/Caddyfile,readonly',
    '--entrypoint',
    '/bin/sh',
    'caddy:2.10.2-alpine',
    '-eu',
  ],
  {
    input: String.raw`
caddy validate --config /etc/caddy/Caddyfile
mkdir -p /srv/fairbooru/guard
cd /srv/fairbooru/guard
sed '/^[a-z.]*fairbooru\.org {/s|^|http://|' /etc/caddy/Caddyfile >/tmp/Caddyfile
cat >>/tmp/Caddyfile <<'EOF'
:8091 {
	respond "dev {http.request.header.X-Forwarded-For} {http.request.header.X-Real-IP}"
}
:8092 {
	respond "prod"
}
EOF
caddy start --config /tmp/Caddyfile
get() {
  wget -qO- --header "Host: $1" --header "X-Forwarded-For: 192.0.2.99" \
    --header "X-Real-IP: 192.0.2.98" http://127.0.0.1/sessions/new
}
blocked() {
  if get "$1" 2>/tmp/result; then exit 1; fi
  grep -q 503 /tmp/result
}
test "$(get dev.fairbooru.org)" = 'dev 127.0.0.1 127.0.0.1'
blocked fairbooru.org
touch prod-enabled dev-paused
test "$(get fairbooru.org)" = prod
blocked dev.fairbooru.org
rm dev-paused
touch dev-storage-down
blocked dev.fairbooru.org
test "$(get fairbooru.org)" = prod
rm dev-storage-down
test "$(get dev.fairbooru.org)" = 'dev 127.0.0.1 127.0.0.1'
touch maintenance
blocked dev.fairbooru.org
blocked fairbooru.org
`,
  },
);
console.log('Verified Azure Compose isolation, Caddy routes, client IP and maintenance controls.');
