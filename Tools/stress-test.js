#!/usr/bin/env node
/*
 * stress-test.js — what a full show looks like: 20 universes with every one of
 * the 512 channels moving, at 40 fps. That is roughly Resolume driving the PCL
 * Pixel Stix flat out.
 *
 *   node stress-test.js [seconds]      # default 20
 *
 * LOOPBACK ONLY, on purpose. This puts real levels on universes 0-19, which are
 * the Pixel Stix universes — it must never reach the lighting network. There is
 * no host argument for that reason. To test over the network, use
 * safe-broadcast-test.js, which holds every channel at zero.
 */
'use strict';
const dgram = require('dgram');

const HOST = '127.0.0.1';          // deliberately not configurable
const PORT = 6454;
const UNIVERSES = 20;
const FPS = 40;
const seconds = Number(process.argv[2] || 20);
const HEADER = Buffer.from('Art-Net\0', 'ascii');

const sock = dgram.createSocket('udp4');
sock.bind();

let seq = 0;
let frame = 0;

function artDmx(universe, sequence, offset) {
  const head = Buffer.alloc(18);
  HEADER.copy(head, 0);
  head.writeUInt16LE(0x5000, 8);
  head.writeUInt16BE(14, 10);
  head[12] = sequence;
  head[14] = universe & 0xff;
  head[15] = (universe >> 8) & 0x7f;
  head.writeUInt16BE(512, 16);
  const data = Buffer.alloc(512);
  for (let ch = 0; ch < 512; ch++) {
    data[ch] = (Math.sin(offset + ch * 0.05) * 127 + 128) & 0xff;   // every channel moves
  }
  return Buffer.concat([head, data]);
}

console.log(`${UNIVERSES} universes x 512 channels at ${FPS} fps to ${HOST}:${PORT} for ${seconds}s`);
console.log(`that is ${UNIVERSES * FPS} packets/s and ${(UNIVERSES * FPS * 530 / 1024).toFixed(0)} KB/s`);

const timer = setInterval(() => {
  seq = seq >= 255 ? 1 : seq + 1;
  frame++;
  for (let u = 0; u < UNIVERSES; u++) {
    sock.send(artDmx(u, seq, frame * 0.08 + u), PORT, HOST);
  }
}, 1000 / FPS);

setTimeout(() => {
  clearInterval(timer);
  sock.close();
  console.log(`done — sent ${frame * UNIVERSES} packets`);
}, seconds * 1000);
