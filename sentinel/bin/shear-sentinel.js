#!/usr/bin/env node
// Shear Sentinel: the command. See ../src/config.js for the options.
import { readFileSync } from 'node:fs';

import { sentinelConfig, configText, SentinelConfigError, USAGE, networkLabel } from '../src/config.js';
import { startSentinel, SentinelStartError } from '../src/sentinel.js';

// Exit codes: 0 stopped when asked; 2 the settings or the start were refused.
const EXIT_REFUSED = 2;
const say = (line) => { process.stdout.write(`${line}\n`); };
const stamp = (line) => say(`${new Date().toISOString()} ${line}`);

async function main() {
  let config;
  try {
    config = sentinelConfig(process.argv.slice(2));
  } catch (e) {
    if (!(e instanceof SentinelConfigError)) throw e;
    process.stderr.write(`shear-sentinel: ${e.message}\nTry --help.\n`);
    return EXIT_REFUSED;
  }
  const label = networkLabel(config.network);
  if (config.help) return say(`${label === null ? '' : `${label}\n\n`}${USAGE.trimEnd()}`) ?? 0;
  if (config.version) {
    const pkg = JSON.parse(readFileSync(new URL('../package.json', import.meta.url), 'utf8'));
    return say(`shear-sentinel ${pkg.version}`) ?? 0;
  }
  if (config.printConfig) return say(configText(config)) ?? 0;
  let running;
  try {
    running = await startSentinel(config, { log: stamp });
  } catch (e) {
    if (!(e instanceof SentinelStartError)) throw e;
    process.stderr.write(`shear-sentinel: ${e.message}\n`);
    return EXIT_REFUSED;
  }
  // A test's parent learns the port from the first message; a shell start has no channel.
  process.send?.({ type: 'up', port: running.port, walletPort: running.walletPort, minerPort: running.minerPort, height: running.node.height });
  // The program that started this one may ask how the node stands, over the process channel
  // it made. Nothing on the network can ask.
  process.on('message', (m) => {
    if (m?.type !== 'status') return;
    const { node, peers, miner } = running;
    process.send({ type: 'status', height: node.height, tip: node.tip.id.toString('hex'), peers: peers.list().length, halted: node.halted, mined: miner ? { ...miner.stats } : null });
  });
  const stop = () => running.stop().then(() => process.exit(0), () => process.exit(1));
  process.once('SIGINT', stop);
  process.once('SIGTERM', stop);
  process.once('disconnect', stop);
  return null;
}

main().then((code) => {
  if (code !== null) process.exitCode = code;
}, (e) => {
  process.stderr.write(`shear-sentinel: fault: ${e?.stack ?? e}\n`);
  process.exit(1);
});
