// Run by publish-cos.py in the deployment host's COS environment.
'use strict';
const crypto = require('node:crypto');
const fs = require('node:fs');
const {COS_BUCKET: Bucket, COS_REGION: Region, COS_SECRET_ID: SecretId,
  COS_SECRET_KEY: SecretKey} = process.env;

async function main() {
  const [action, Key, size, hash, expectedBucket, expectedRegion, modulePath, stage] = process.argv.slice(2);
  if (process.argv[1] !== '-' || !Bucket || !Region || !SecretId || !SecretKey ||
      Bucket !== expectedBucket || Region !== expectedRegion ||
      !/^\/[a-zA-Z0-9_./-]+$/.test(modulePath) || modulePath.includes('..')) {
    throw Error('binding');
  }
  const types = {
    exe: 'application/vnd.microsoft.portable-executable',
    zip: 'application/zip',
    apk: 'application/vnd.android.package-archive',
  };
  if (!/^(pc\/xx-link\/xx-link-\d+\.\d+\.\d+-x64-(setup\.exe|portable\.zip)|apk\/xx-link\/xx-link-\d+\.\d+\.\d+-arm64-v8a\.apk)$/.test(Key) ||
      !/^[1-9]\d{0,8}$/.test(size) || !/^[a-f0-9]{64}$/.test(hash) ||
      !['publish', 'verify', 'check'].includes(action)) {
    throw Error('invalid input');
  }
  const COS = require(modulePath);
  const cos = new COS({SecretId, SecretKey, Protocol: 'https:'});
  const object = {Bucket, Region, Key};
  const headers = {
    'Content-Type': types[Key.split('.').pop()],
    'Content-Disposition': 'attachment; filename="' + Key.split('/').pop() + '"',
    'Cache-Control': 'public, max-age=31536000, immutable',
    'x-cos-meta-sha256': hash,
    'x-cos-forbid-overwrite': 'true',
  };
  let head = await cos.headObject(object).catch(err => {
    if (err.statusCode === 404 && action !== 'verify') return null;
    throw err;
  });
  if (!head) {
    if (action === 'check') {
      process.stdout.write(JSON.stringify({missing: true}));
      return;
    }
    if (!/^\/var\/tmp\/xx-link-[0-9]+-(android|setup|portable)-[a-zA-Z0-9]{8}$/.test(stage)) {
      throw Error('invalid input');
    }
    const file = stage + '/artifact';
    if (fs.realpathSync(file) !== file || !fs.statSync(file).isFile() ||
        fs.statSync(file).size !== Number(size)) throw Error('object mismatch');
    const Body = fs.readFileSync(file);
    if (crypto.createHash('sha256').update(Body).digest('hex') !== hash) {
      throw Error('object mismatch');
    }
    await cos.putObject({...object, Body, Headers: headers,
      ContentMD5: crypto.createHash('md5').update(Body).digest('base64')});
    head = await cos.headObject(object);
  }
  if (head.statusCode !== 200 || head.headers['content-length'] !== size ||
      head.headers['content-type'] !== headers['Content-Type'] ||
      head.headers['x-cos-meta-sha256'] !== hash) {
    throw Error('object mismatch');
  }
  const res = await cos.getObject(object);
  if (res.statusCode !== 200 || res.Body.length !== Number(size) ||
      crypto.createHash('sha256').update(res.Body).digest('hex') !== hash) {
    throw Error('readback failure');
  }
  process.stdout.write(JSON.stringify({cosHead: head.statusCode, cosGet: res.statusCode,
    contentType: head.headers['content-type'], sha256: hash, size: Number(size)}));
}

main().catch(err => {
  const safe = ['binding', 'invalid input', 'object mismatch', 'readback failure'];
  console.error('COS:', safe.includes(err.message) ? err.message : Number(err.statusCode) || 'SDK error');
  process.exitCode = 1;
});
