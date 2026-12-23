#!/usr/bin/env node
// Shear Sentinel: the command, on this process. See ../src/command.js for what it does and
// ../src/config.js for the options.
import { runCommand } from '../src/command.js';
import { faultText } from '../src/sentinel.js';

// A fault that ends the program, wherever it was thrown: told without the name of any folder
// (src/sentinel.js faultText), and the program ends with 1.
const ended = (e) => {
  process.stderr.write(`shear-sentinel: fault: ${faultText(e)}\n`);
  process.exit(1);
};
process.on('uncaughtException', ended);
runCommand(process.argv.slice(2)).then((code) => {
  if (code !== null) process.exitCode = code;
}, ended);
