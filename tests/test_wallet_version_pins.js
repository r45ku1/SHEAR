/**
 * wallet/pubspec.yaml is the one source of the wallet release pin (x.y of
 * x.y.z+N). The wallet pack dispatches build with --build-name from it, so
 * every other copy in the tree must say the same: the PKGBUILD once said 0.71
 * while the app said 0.72, and a pack built from it would have named a 0.72
 * wallet 0.71 (Raskul 26 Oct: fix it at the source).
 */
import { describe, it } from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';

const read = (p) => fs.readFileSync(new URL(`../${p}`, import.meta.url), 'utf8').replace(/\r/g, '');
const one = (text, re, what) => {
  const m = re.exec(text);
  assert.ok(m, what);
  return m[1];
};

describe('wallet version pins', () => {
  const pubspec = read('wallet/pubspec.yaml');
  const pin = one(pubspec, /^version: (\d+\.\d+\.\d+)\+\d+$/m, 'pubspec version x.y.z+N');

  it('every copy of the release pin is pubspec\'s', () => {
    const pkgbuild = read('wallet/pack/archlinux/PKGBUILD');
    const copies = {
      'pubspec description': one(pubspec, /^description: ".* (\d+\.\d+\.\d+)"$/m, 'pubspec description'),
      'pubspec displayed pin': one(pubspec, /Displayed pin is (\d+\.\d+\.\d+)\./, 'pubspec comment'),
      'PKGBUILD pkgver': one(pkgbuild, /^pkgver=(.+)$/m, 'pkgver'),
      'PKGBUILD pkgdesc': one(pkgbuild, /^pkgdesc='.* (\d+\.\d+\.\d+)'$/m, 'pkgdesc'),
      kWalletRelease: one(read('wallet/lib/main.dart'), /^const kWalletRelease = '(.+)';$/m, 'kWalletRelease'),
      'Android versionName': one(read('wallet/android/app/build.gradle.kts'), /^\s*versionName = "(.+)"$/m, 'versionName'),
      kWalletVersion: one(read('wallet/lib/main.dart'), /^const kWalletVersion = '(.+)';$/m, 'kWalletVersion'),
    };
    for (const [where, got] of Object.entries(copies)) assert.equal(got, pin, `${where} is ${got}, pubspec is ${pin}`);
  });

  it('the old command-line wallet is not built, packed or shipped', () => {
    const exists = (p) => fs.existsSync(new URL(`../${p}`, import.meta.url));
    assert.equal(exists('wallet/bin/shear.dart'), false, 'its entry point is gone');
    const list = (dir, re) => fs.readdirSync(new URL(`../${dir}/`, import.meta.url), { recursive: true })
      .map((f) => `${dir}/${String(f).replaceAll('\\', '/')}`).filter((f) => re.test(f));
    const builders = [
      ...list('.github/workflows', /\.ya?ml$/),
      ...list('scripts/packaging', /(\.sh|\.py|\/Dockerfile\.\w+)$/),
      ...list('wallet/pack', /(\.sh|\.py|\.ps1|\/PKGBUILD)$/),
    ];
    assert.ok(builders.includes('.github/workflows/wallet-release.yml') && builders.includes('scripts/packaging/stage_packs.py'));
    for (const f of builders) {
      assert.doesNotMatch(read(f), /bin\/shear\.dart|dist-cli|dart build cli|shear-cli|SHEAR_CLI_BIN|-cli\.tar\.gz|kCliVersion/, f);
    }
    for (const f of ['README.md', 'wallet/README.md', 'wallet/RELEASES.md', 'site/docs/content.js', 'site/wallet/index.html']) {
      assert.doesNotMatch(read(f), /bin\/shear\.dart|shear restore|shear backup/, f);
    }
    // No app file loads the old command-line code.
    for (const f of list('wallet/lib', /\.dart$/)) assert.doesNotMatch(read(f), /^(import|export|part) .*shear_cli\.dart/m, f);
  });

  it('the mainnet wallet names no test network and its package comes from the mainnet releases', () => {
    const pubspec = read('wallet/pubspec.yaml');
    const pkgbuild = read('wallet/pack/archlinux/PKGBUILD');
    assert.doesNotMatch(one(pubspec, /^description: (.*)$/m, 'pubspec description'), /testnet/i);
    assert.doesNotMatch(one(pkgbuild, /^pkgdesc=(.*)$/m, 'pkgdesc'), /testnet/i);
    assert.equal(one(pkgbuild, /^source=\("(.+)"\)$/m, 'source'), 'https://git.shear.digital/russell/SHEAR/releases/download/v${_release}/shear-wallet-${pkgver}-linux.zip');
    // The tag is that of the release the wallet names on its settings page.
    assert.equal(one(pkgbuild, /^_release=(\S+)$/m, '_release'), one(read('wallet/lib/main.dart'), /^const kWalletRelease = '(\d+\.\d+\.\d+)';$/m, 'kWalletRelease'));
    assert.doesNotMatch(pkgbuild, /testnet/i);
  });

  it('no document sends a user to the tree\'s PKGBUILD, which holds places the packer fills in', () => {
    assert.match(read('wallet/pack/archlinux/PKGBUILD'), /@[A-Z0-9_]+@/, 'the tree\'s copy is a template');
    const readme = read('wallet/README.md');
    assert.doesNotMatch(readme, /the tree includes `PKGBUILD`/);
    const arch = one(readme, /^\| Arch \| (.*) \|$/m, 'the Arch row');
    assert.match(arch, /`shear-wallet-<pin>-archlinux\.zip`/);
    assert.match(arch, /makepkg/);
  });

  it('no stale copy of the wallet-windows workflow sits outside .github', () => {
    assert.equal(fs.existsSync(new URL('../wallet/pack/github-wallet-windows.yml', import.meta.url)), false);
  });

  it('the Android build takes the one Gradle whose SHA-256 is written beside its version', () => {
    const wrapper = read('wallet/android/gradle/wrapper/gradle-wrapper.properties');
    assert.equal(one(wrapper, /^distributionUrl=(.*)$/m, 'the Gradle it takes'), 'https\\://services.gradle.org/distributions/gradle-9.1.0-all.zip');
    assert.equal(one(wrapper, /^distributionSha256Sum=(.*)$/m, 'its sum'), 'b84e04fa845fecba48551f425957641074fcc00a88a84d2aae5808743b35fc85');
  });

  it('the README says the oldest Android and Windows the packs run on', () => {
    const ANDROID = { 28: '9', 29: '10', 30: '11', 31: '12', 33: '13', 34: '14', 35: '15', 36: '16' };
    const gradle = read('wallet/android/app/build.gradle.kts');
    const version = ANDROID[one(gradle, /^\s*minSdk = (\d+)$/m, 'minSdk')];
    assert.ok(version, 'a known Android version');
    const readme = read('README.md');
    assert.equal(one(readme, /Continuum needs Android (\d+) or newer/, 'the Android line'), version);
    assert.match(readme, /On Windows, Continuum needs 64-bit Windows 10 or newer/);
    // The wallet's own program names Windows 10 and 11 as what it is for, and no older one.
    const manifest = read('wallet/windows/runner/runner.exe.manifest');
    assert.deepEqual(manifest.match(/supportedOS Id="[^"]+"/g), ['supportedOS Id="{8e0f7a12-bfb3-4fe8-b9a5-48fd50a15a9a}"']);
  });
});
