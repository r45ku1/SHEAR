#!/usr/bin/env node
// Shear Sentinel: the command, on this process. See ../src/command.js for what it does and
// ../src/config.js for the options.
import { runCommand } from '../src/command.js';

runCommand(process.argv.slice(2)).then((code) => {
  if (code !== null) process.exitCode = code;
}, (e) => {
  process.stderr.write(`shear-sentinel: fault: ${e?.stack ?? e}\n`);
  process.exit(1);
});
