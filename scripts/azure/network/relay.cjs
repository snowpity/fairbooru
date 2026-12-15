// A raw TCP proxy keeps S3 signatures, conditional headers and range reads intact.
// The container has no host network or privileges. Start only after the host
// moves its WireGuard interface into this network namespace.
const net = require('node:net');
const os = require('node:os');
const fs = require('node:fs');

const [, , side, target] = process.argv;
if (!['azure', 'crucible'].includes(side) || !net.isIPv4(target)) process.exit(1);
const azure = side === 'azure';
if (!azure) {
  // End the connection if the disk 3 supervisor disappears or stalls.
  setInterval(() => {
    if (Math.abs(Date.now() - fs.statSync('/lease').mtimeMs) > 20000) process.exit(1);
  }, 5000);
}

function start(attempt) {
  const links = os.networkInterfaces();
  const ipv4 = name => links[name]?.find(a => a.family === 'IPv4')?.address;
  const tunnel = ipv4('fbwg-dev');
  const docker = ipv4('eth0');
  if (!docker || !tunnel) {
    if (attempt === 60) process.exit(1);
    setTimeout(() => start(attempt + 1), 500);
    return;
  }
  if (tunnel !== (azure ? '10.253.45.1' : '10.253.45.2')) process.exit(1);
  const proxy = net.createServer(input => {
    if (azure ? input.remoteAddress === target : input.remoteAddress !== '10.253.45.1') return input.destroy();
    const output = net.connect({ host: target, port: 8080, localAddress: azure ? tunnel : docker });
    const close = () => {
      input.destroy();
      output.destroy();
    };
    for (const socket of [input, output]) {
      socket.setTimeout(120000, close);
      socket.on('error', close);
      socket.on('close', close);
    }
    input.pipe(output).pipe(input);
  });
  proxy.maxConnections = 24;
  proxy.listen(8080, azure ? docker : tunnel);
}
start(0);
