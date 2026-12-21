// Shear Sentinel: what the command does (bin/shear-sentinel.js runs it on the real process).
// See config.js for the options. runCommand(argv, { proc, start, say, stamp }) resolves to the
// exit code, or to null while the node runs: proc is the process (its signals, its channel to
// the program that started it, and exit), start is startSentinel.
import { readFileSync } from 'node:fs';

import { sentinelConfig, configText, SentinelConfigError, USAGE, networkLabel } from './config.js';
import { startSentinel, SentinelStartError, statusReply } from './sentinel.js';

// Exit codes: 0 stopped when asked; 2 the settings or the start were refused.
export const EXIT_REFUSED = 2;

export async function runCommand(argv, {
  proc = process,
  start = startSentinel,
  say = (line) => { proc.stdout.write(`${line}\n`); },
  stamp = (line) => say(`${new Date().toISOString()} ${line}`),
  sayError = (text) => { proc.stderr.write(text); },
} = {}) {
  let config;
  try {
    config = sentinelConfig(argv);
  } catch (e) {
    if (!(e instanceof SentinelConfigError)) throw e;
    sayError(`shear-sentinel: ${e.message}\nTry --help.\n`);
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
    running = await start(config, { log: stamp });
  } catch (e) {
    if (!(e instanceof SentinelStartError)) throw e;
    sayError(`shear-sentinel: ${e.message}\n`);
    return EXIT_REFUSED;
  }
  // A test's parent learns the port from the first message; a shell start has no channel.
  proc.send?.({ type: 'up', port: running.port, walletPort: running.walletPort, minerPort: running.minerPort, height: running.node.height });
  // The program that started this one may ask how the node stands, over the process channel
  // it made (statusReply). Nothing on the network can ask.
  proc.on('message', (m) => {
    if (m?.type !== 'status') return;
    proc.send(statusReply(running));
  });
  const stop = () => running.stop().then(() => proc.exit(0), () => proc.exit(1));
  proc.once('SIGINT', stop);
  proc.once('SIGTERM', stop);
  proc.once('disconnect', stop);
  return null;
}
