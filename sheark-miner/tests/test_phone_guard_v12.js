import { describe, it, before, after } from 'node:test';
import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import fs from 'node:fs';
import net from 'node:net';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const here = path.dirname(fileURLToPath(import.meta.url));
const minerSrc = path.join(here, '..', 'src');
const driver = path.join(here, 'phone_guard_main.c');
const guard = path.join(minerSrc, 'phone_guard.c');
const entry = path.join(minerSrc, 'sheark_miner.c');
const outDir = path.join(here, '.phone-guard-out');
const bin = path.join(outDir, 'phone-guard');
const binAndroid = path.join(outDir, 'phone-guard-android');

const REFUSAL =
  'ShearK will not run on a phone or tablet.\n' +
  'Mining is only allowed on processors with suitable airflow, such as a PC or laptop; phones and tablets lack it.\n';

function compileOne(out, extra) {
  const cc = spawnSync('gcc', [
    '-O2', '-std=c11', '-Wall', '-Wextra', '-Werror',
    ...extra,
    '-I', minerSrc,
    '-o', out,
    driver, guard,
  ], { encoding: 'utf8', timeout: 300000 });
  assert.equal(cc.status, 0, cc.stderr || cc.stdout || String(cc.error));
}

function compile() {
  fs.mkdirSync(outDir, { recursive: true });
  compileOne(bin, []);
  compileOne(binAndroid, ['-D__ANDROID__']);
}

function listen() {
  return new Promise((resolve, reject) => {
    const sockets = [];
    const server = net.createServer((sock) => {
      sockets.push(sock);
      sock.end();
    });
    server.once('error', reject);
    server.listen(0, '127.0.0.1', () => resolve({ server, sockets }));
  });
}

function put(root, rel, text) {
  const dest = path.join(root, ...rel.split('/'));
  fs.mkdirSync(path.dirname(dest), { recursive: true });
  fs.writeFileSync(dest, text);
}

async function runBin(which, fixture, setup, extraEnv) {
  const gate = await listen();
  const addr = gate.server.address();
  const root = path.join(outDir, `root-${fixture}-${process.hrtime.bigint().toString()}`);
  fs.mkdirSync(root, { recursive: true });
  if (setup) setup(root);
  const env = { ...process.env };
  delete env.ANDROID_ROOT;
  delete env.ANDROID_DATA;
  if (extraEnv) Object.assign(env, extraEnv);
  const got = spawnSync(which, [fixture, '127.0.0.1', String(addr.port), root], {
    encoding: 'utf8',
    timeout: 10000,
    env,
  });
  if (gate.sockets.length === 0) {
    await new Promise((resolve) => {
      const timer = setTimeout(resolve, 300);
      gate.server.once('connection', () => {
        clearTimeout(timer);
        resolve();
      });
    });
  }
  await new Promise((resolve) => gate.server.close(resolve));
  for (const sock of gate.sockets) sock.destroy();
  fs.rmSync(root, { recursive: true, force: true });
  return {
    status: got.status,
    stderr: got.stderr || '',
    stdout: got.stdout || '',
    connections: gate.sockets.length,
  };
}

async function expectRefuse(which, fixture, setup, extraEnv) {
  const got = await runBin(which, fixture, setup, extraEnv);
  assert.equal(got.connections, 0, `${fixture} reached the pool listener`);
  assert.notEqual(got.status, 0, `${fixture} exited 0`);
  assert.equal(got.stderr, REFUSAL, fixture);
  assert.equal(got.stdout, '', fixture);
}

async function expectAllow(fixture, setup, extraEnv) {
  const got = await runBin(bin, fixture, setup, extraEnv);
  assert.equal(got.status, 0, fixture);
  assert.equal(got.connections, 1, fixture);
  assert.equal(got.stderr, '', fixture);
  assert.equal(got.stdout, '', fixture);
}

describe('ShearK phone refusal (section 8)', () => {
  before(compile);
  after(() => {
    fs.rmSync(outDir, { recursive: true, force: true });
  });

  it('an iPhone or iPad machine id refuses and does not reach a local pool listener', async () => {
    for (const fixture of ['iphone', 'ipad']) {
      await expectRefuse(bin, fixture);
    }
  });

  it('iPod, a desktop, this host, a Hand Held chassis, and a screen size do not refuse', async () => {
    for (const fixture of ['ipod', 'iphone-lower', 'desktop', 'local']) {
      await expectAllow(fixture);
    }
    await expectAllow('files', (root) => {
      put(root, 'sys/class/dmi/id/chassis_type', 'Hand Held\n');
    });
    await expectAllow('files', (root) => {
      put(root, 'sys/class/graphics/fb0/virtual_size', '1080,2400\n');
    });
  });

  it('a ro.build key refuses, including a tablet, whitespace, and every prop path', async () => {
    await expectRefuse(bin, 'files', (root) => {
      put(root, 'system/build.prop', 'ro.build.version.sdk=33\n');
    });
    await expectRefuse(bin, 'files', (root) => {
      put(root, 'system/build.prop', 'ro.build.characteristics=tablet\n');
    });
    await expectRefuse(bin, 'files', (root) => {
      put(root, 'system/build.prop', ' \tro.build.version.sdk=33\n');
    });
    for (const rel of [
      'vendor/build.prop',
      'system_root/system/build.prop',
      'product/build.prop',
      'product/etc/build.prop',
      'odm/build.prop',
      'odm/etc/build.prop',
      'default.prop',
      'prop.default',
    ]) {
      await expectRefuse(bin, 'files', (root) => {
        put(root, rel, 'ro.build.version.sdk=33\n');
      });
    }
  });

  it('a comment, a ro.product key, and an over-long tail are not a ro.build fact', async () => {
    await expectAllow('files', (root) => {
      put(root, 'system/build.prop', '# ro.build.version.sdk=33\n');
    });
    await expectAllow('files', (root) => {
      put(root, 'system/build.prop', 'ro.product.model=Pixel\n');
    });
    await expectAllow('files', (root) => {
      put(root, 'system/build.prop', `${'#'.repeat(511)}ro.build.version.sdk=33\n`);
    });
  });

  it('an unreadable prop path still refuses', async () => {
    await expectRefuse(bin, 'files', (root) => {
      fs.mkdirSync(path.join(root, 'system', 'build.prop'), { recursive: true });
    });
  });

  it('a stat denial other than a missing path still refuses', async () => {
    await expectRefuse(bin, 'files', (root) => {
      const dir = path.join(root, 'odm');
      fs.mkdirSync(dir, { recursive: true });
      fs.chmodSync(dir, 0o000);
    }, { SHEARK_DROP_DAC: '1' });
  });

  it('an unreadable regular prop file still refuses', async () => {
    await expectRefuse(bin, 'files', (root) => {
      put(root, 'vendor/build.prop', 'ro.product.model=desk\n');
      fs.chmodSync(path.join(root, 'vendor', 'build.prop'), 0o000);
    }, { SHEARK_DROP_DAC: '1' });
  });

  it('the first chunk of an over-long ro.build line still refuses', async () => {
    const head = 'ro.build.version.sdk=33';
    const exact = head + 'x'.repeat(511 - head.length);
    assert.equal(exact.length, 511);
    await expectRefuse(bin, 'files', (root) => {
      put(root, 'system/build.prop', exact);
    });
    await expectRefuse(bin, 'files', (root) => {
      put(root, 'system/build.prop', `${exact}TAIL\n`);
    });
  });

  it('a desktop kernel banner that mentions Android is not an Android release', async () => {
    await expectAllow('files', (root) => {
      put(root, 'proc/version',
        'Linux version 6.8.0-40-generic (build@android-builder) (Android (stable) clang version 17.0.0) #1 SMP\n');
    });
    await expectAllow('files', (root) => {
      put(root, 'proc/version', 'Android (8457321) clang version 14.0.0 built this\n');
    });
  });

  it('a non-prop Android fact refuses even when build.prop cannot be read', async () => {
    for (const rel of ['system/bin/getprop', 'system/bin/linker64', 'dev/__properties__']) {
      await expectRefuse(bin, 'files', (root) => {
        put(root, rel, '');
      });
    }
    await expectRefuse(bin, 'files', (root) => {
      put(root, 'proc/version', 'Linux version 5.10.0-android12-0\n');
    });
    await expectRefuse(bin, 'files', () => {}, { ANDROID_ROOT: '/system' });
    await expectRefuse(bin, 'files', () => {}, { ANDROID_DATA: '/data' });
  });

  it('an Android compile refuses a desktop', async () => {
    await expectRefuse(binAndroid, 'desktop');
  });

  it('an iOS build includes the Apple header and tests the macro', () => {
    const text = fs.readFileSync(guard, 'utf8');
    const apple = text.indexOf('#if defined(__APPLE__)');
    const header = text.indexOf('#include <TargetConditionals.h>');
    assert.ok(apple >= 0 && header > apple, 'TargetConditionals.h is not under __APPLE__');
    assert.ok(text.includes('defined(TARGET_OS_IPHONE) && TARGET_OS_IPHONE'));
    assert.equal(/\|\|\s*TARGET_OS_IPHONE\b/.test(text), false);
  });

  it('prop and path checks are compiled only on Linux', () => {
    const text = fs.readFileSync(guard, 'utf8');
    assert.equal(text.includes('#if !defined(_WIN32)'), false);
    assert.ok(text.includes('#if defined(__linux__)'));
    assert.ok(text.includes('hw.machine'));
    const pre = spawnSync('gcc', [
      '-U__linux__', '-U__linux', '-Ulinux',
      '-E', '-I', minerSrc, guard,
    ], { encoding: 'utf8', timeout: 300000 });
    assert.equal(pre.status, 0, pre.stderr || String(pre.error));
    for (const needle of ['system/build.prop', 'ANDROID_ROOT', 'system/bin/getprop']) {
      assert.equal(pre.stdout.includes(needle), false, needle);
    }
  });

  it('the shipped miner entry calls the decision before stamp, help, pool, solo, or hashing', () => {
    const text = fs.readFileSync(entry, 'utf8');
    const body = text.slice(text.indexOf('int main('));
    const refuseAt = body.indexOf('sheark_refuse_phone(');
    assert.ok(refuseAt > 0, 'main does not call sheark_refuse_phone');
    for (const mark of ['--stamp', 'device_inventory(', 'usage(', '"--pool"', '"--solo"', 'shear_hash_set_backend(']) {
      const at = body.indexOf(mark);
      assert.ok(at > refuseAt, `${mark} is not after the phone check`);
    }
  });

  it('the shipped decision file makes no network call and runs nothing', () => {
    const text = fs.readFileSync(guard, 'utf8');
    for (const call of ['socket(', 'connect(', 'getaddrinfo(', 'send(', 'recv(', 'listen(', 'popen(', 'execv', 'system(']) {
      assert.equal(text.includes(call), false, `phone_guard.c contains ${call}`);
    }
  });
});
