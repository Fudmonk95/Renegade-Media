import base64, hashlib, io, json, pathlib, tarfile, zipfile, sys
root = pathlib.Path(__file__).resolve().parent.parent
manifest = json.loads((root / 'ci/overlay-manifest.json').read_text())
def digest(data): return hashlib.sha256(data).hexdigest()
base = pathlib.Path(sys.argv[1])
assert digest(base.read_bytes()) == '282eb46bb0c592aa0dabf00fef1afc24cbe51bbca88d956e162bbf0fe81a918c', 'Unexpected original source archive'
dest = root / 'source'
dest.mkdir()
with zipfile.ZipFile(base) as z:
    for member in z.infolist():
        path = pathlib.PurePosixPath(member.filename)
        assert not path.is_absolute() and '..' not in path.parts and path.parts[0] == 'Renegade-Media-Android-1.0-Preview'
        if member.is_dir(): continue
        target = dest.joinpath(*path.parts[1:])
        target.parent.mkdir(parents=True, exist_ok=True)
        target.write_bytes(z.read(member))
        target.chmod(((member.external_attr >> 16) & 0o777) or 0o644)
payload = base64.b64decode(''.join(p.read_text().strip() for p in sorted((root/'ci').glob('overlay-*.b64'))), validate=True)
assert digest(payload) == manifest['sha256']
with tarfile.open(fileobj=io.BytesIO(payload), mode='r:gz') as tar:
    assert sorted(tar.getnames()) == sorted(manifest['changed'])
    for member in tar:
        p = pathlib.PurePosixPath(member.name)
        assert member.isfile() and not p.is_absolute() and '..' not in p.parts
        data = tar.extractfile(member).read()
        assert digest(data) == manifest['changed'][member.name]
        target = dest.joinpath(*p.parts)
        target.parent.mkdir(parents=True, exist_ok=True)
        target.write_bytes(data)
        target.chmod(member.mode & 0o777)
assert not manifest['deleted']
out = root/'out'
out.mkdir()
with zipfile.ZipFile(out/'Renegade-Media-Preview3-test-source.zip', 'w', zipfile.ZIP_DEFLATED, strict_timestamps=False) as sourcezip:
    for p in sorted(dest.rglob('*')):
        if p.is_file():
            assert p.name not in {'local.properties','local.dev.properties','keys.properties'}
            assert p.suffix not in {'.jks','.keystore','.p12'} or p.relative_to(dest).as_posix() == 'app/src/test/resources/subtitle-redirect-test.p12'
            sourcezip.write(p, 'Renegade-Media-Android-1.0-Preview3-Test/'+p.relative_to(dest).as_posix())
print('Verified pinned source, overlay and clean corresponding-source ZIP')
