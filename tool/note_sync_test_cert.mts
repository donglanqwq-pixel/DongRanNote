import assert from 'node:assert/strict';
import { generateKeyPairSync, randomBytes, sign, type KeyObject } from 'node:crypto';

function der(tag: number, ...parts: Buffer[]) {
  const value = Buffer.concat(parts), size = value.length;
  assert.ok(size < 65536);
  const length = size < 128 ? Buffer.from([size]) : size < 256 ? Buffer.from([0x81, size]) : Buffer.from([0x82, size >> 8, size & 255]);
  return Buffer.concat([Buffer.from([tag]), length, value]);
}
export const keys = () => generateKeyPairSync('rsa', { modulusLength: 2048 });
const name = (value: string) => der(0x30, der(0x31, der(0x30, Buffer.from('0603550403', 'hex'), der(0x0c, Buffer.from(value)))));
export function certificate(pair: ReturnType<typeof keys>, subject: string, issuer: string,
  signingKey: KeyObject, authority = false, server = false) {
  const algorithm = Buffer.from('300d06092a864886f70d01010b0500', 'hex');
  const time = (value: number) => der(0x17, Buffer.from(new Date(value).toISOString().replace(/[-:T]/g, '').slice(2, 14) + 'Z'));
  const extensions: Buffer[] = [];
  const extension = (oid: string, critical: boolean, value: Buffer) => der(0x30,
    Buffer.from(oid, 'hex'), ...(critical ? [der(1, Buffer.from([0xff]))] : []), der(4, value));
  if (authority) {
    extensions.push(extension('0603551d13', true, der(0x30, der(1, Buffer.from([0xff])))));
    extensions.push(extension('0603551d0f', true, der(3, Buffer.from([1, 6]))));
  }
  if (server) {
    extensions.push(extension('0603551d11', false, der(0x30, der(0x82, Buffer.from('localhost')), der(0x87, Buffer.from([127, 0, 0, 1])))));
    extensions.push(extension('0603551d25', false, der(0x30, Buffer.from('06082b06010505070301', 'hex'))));
  }
  const serial = randomBytes(8); serial[0] &= 0x7f; serial[0] |= 1;
  const tbs = der(0x30, der(0xa0, der(2, Buffer.from([2]))), der(2, serial), algorithm, name(issuer),
    der(0x30, time(Date.now() - 86400000), time(Date.now() + 90 * 86400000)), name(subject),
    pair.publicKey.export({ type: 'spki', format: 'der' }),
    ...(extensions.length ? [der(0xa3, der(0x30, ...extensions))] : []));
  const encoded = der(0x30, tbs, algorithm, der(3, Buffer.from([0]), sign('RSA-SHA256', tbs, signingKey)));
  return '-----BEGIN CERTIFICATE-----\n' + encoded.toString('base64').match(/.{1,64}/g)!.join('\n') + '\n-----END CERTIFICATE-----\n';
}
