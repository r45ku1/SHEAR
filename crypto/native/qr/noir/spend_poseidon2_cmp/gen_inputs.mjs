// Input file of the Poseidon2 comparable: random secrets and a random 40-deep path.
// usage: node gen_inputs.mjs <out Prover.toml>
import { writeFileSync } from 'node:fs';
import { randomBytes } from 'node:crypto';
const f = () => `"0x${Buffer.concat([Buffer.from([0]), randomBytes(31)]).toString('hex')}"`;
const bits = Array.from({ length: 40 }, () => randomBytes(1)[0] & 1 ? 'true' : 'false');
const path = () => `[${Array.from({ length: 40 }, f).join(', ')}]`;
const input = (value, dummy) => `[[inputs]]\nsk = ${f()}\nd = ${f()}\nvalue = "${value}"\nrho = ${f()}\nr = ${f()}\nindex_bits = [${bits.join(', ')}]\nsiblings = ${path()}\ndummy = ${dummy}\n`;
const output = (value) => `[[outputs]]\naddr = ${f()}\nvalue = "${value}"\nr = ${f()}\n`;
writeFileSync(process.argv[2], `fee = "1000"\ndigest = ${f()}\n\n${input(5000000011n, false)}\n${input(0n, true)}\n${output(1234567890n)}\n${output(5000000011n - 1234567890n - 1000n)}`);
