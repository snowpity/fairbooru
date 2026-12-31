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
    '.secrets.env': [
      'SECRET_KEY_BASE=app-only$#value',
      'FAIRBOORU_JANNY_TOKEN=app-token',
      'AWS_ACCESS_KEY_ID=app-id',
      'AWS_SECRET_ACCESS_KEY=app-secret',
    ].join('\n'),
    '.postgres.secrets.env': 'POSTGRES_PASSWORD=database-only',
    '.google-workspace.secrets.env': 'GOOGLE_WORKSPACE_CLIENT_SECRET=google-only',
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
      assert.equal(env.AWS_ACCESS_KEY_ID, storage ? 'disabled' : phoenix ? 'app-id' : undefined);
      assert.equal(env.AWS_SECRET_ACCESS_KEY, storage ? 'disabled' : phoenix ? 'app-secret' : undefined);
      assert.equal(env.FAIRBOORU_OBJECT_PREFIX, phoenix ? project : undefined);
      if (!phoenix)
        assert.deepEqual(
          Object.keys(env).filter(key => /^(AWS|S3)_/.test(key)),
          [],
        );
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
    const media = services.mediaproc;
    assert.equal(Number(media.mem_limit), (dev ? 640 : 1152) * 1024 ** 2);
    assert.equal(media.environment.MAGICK_THREAD_LIMIT, '1');
    assert.equal(media.environment.MAGICK_MEMORY_LIMIT, '128MiB');
    assert.equal(media.environment.MAGICK_MAP_LIMIT, '128MiB');
    assert.ok(memory <= (dev ? 3.25 : 3.75) * 1024 ** 3);
    assert.equal(services.web.ports.length, 1);
    assert.equal(services.web.ports[0].host_ip, '127.0.0.1');
    assert.equal(services.web.ports[0].published, String(port));
    assert.equal(services.web.environment.FAIRBOORU_CADDY_TRUSTED_IP, subnet + '.1/32');
    return memory;
  } finally {
    rmSync(directory, { recursive: true, force: true });
  }
}

const devMemory = verify('dev', 8091, '172.29.81');
const prodMemory = verify('prod', 8092, '172.29.82');
assert.ok(devMemory + prodMemory <= 7 * 1024 ** 3, 'Reserve at least 1 GiB for the host');

// The inner proxy gets no storage keys or plugin. Put synthetic static files
// under the protected paths to catch both accidental file serving and fallthrough.
execFileSync(
  'docker',
  [
    'run',
    '--rm',
    '-i',
    '--network',
    'none',
    '--add-host',
    'app:127.0.0.1',
    '--mount',
    'type=bind,src=' + join(azure, 'web.Caddyfile') + ',dst=/etc/caddy/Caddyfile,readonly',
    '-e',
    'FAIRBOORU_CADDY_TRUSTED_IP=127.0.0.1',
    '--entrypoint',
    '/bin/sh',
    'caddy:2.11.9-alpine',
    '-eu',
  ],
  {
    input: String.raw`
cp /etc/caddy/Caddyfile /tmp/Caddyfile
cat >>/tmp/Caddyfile <<'EOF'
:4000 {
	respond "phoenix"
}
EOF
denied='avatars/file.png spns/file.png badge-img/file.png tag-img/file.png
fairbooru-dev/images/file.png fairbooru-prod/images/file.png images/2026/1/file.png images/2025/2 images/file.png'
for path in $denied img/1/full.png images/no_avatar.svg css/application.css; do
  mkdir -p "/var/www/$(dirname "$path")"
  echo "static" >"/var/www/$path"
done
caddy start --config /tmp/Caddyfile
for path in $denied avatars spns badge-img tag-img fairbooru-dev fairbooru-prod; do
  for header in 'Accept: */*' 'Range: bytes=0-1'; do
    if wget -S -O- --header "$header" "http://127.0.0.1/$path" 2>/tmp/result; then exit 1; fi
    grep -q '404 Not Found' /tmp/result
  done
done
for path in img/1/full.png images/new images/123 images/123/tags sessions/new; do
  test "$(wget -qO- "http://127.0.0.1/$path")" = phoenix
done
for path in images/no_avatar.svg css/application.css; do
  test "$(wget -qO- "http://127.0.0.1/$path")" = static
done
`,
  },
);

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
