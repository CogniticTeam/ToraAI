#!/usr/bin/env python3
"""Validate bundled translations, placeholders and localized Swift source keys."""
from pathlib import Path
import collections,json,re,subprocess,tempfile,platform
ROOT=Path(__file__).resolve().parents[2]
manifest=json.loads((ROOT/'ios/localization-manifest.json').read_text())['strings']
codes=['en','en-GB','zh-Hans','zh-HK','zh-Hant']
errors=[]
actual={path.stem for path in (ROOT/'ios/Covey/Resources').glob('*.lproj')}
if actual!=set(codes):errors.append('Unexpected language bundles: '+repr(sorted(actual ^ set(codes))))
def tokens(s):return sorted(re.findall(r'%(?:\d+\$)?@|%%',s))
for code in codes:
 folder=ROOT/'ios/Covey/Resources'/(code+'.lproj')
 try:
  raw=subprocess.check_output(['plutil','-convert','json','-o','-',str(folder/'Localizable.strings')]);entries=json.loads(raw)
 except Exception:errors.append(code+': invalid strings file');continue
 if set(entries)!=set(manifest):errors.append(code+': missing or extra keys')
 for key,row in manifest.items():
  value=entries.get(key)
  if not isinstance(value,str) or not value.strip():errors.append(code+': empty '+key);continue
  if tokens(value)!=tokens(row['source']):errors.append(code+': invalid placeholders '+key)
  if tokens(row['source']) and re.search(r'%(?!\d+\$@|@|%)',value):errors.append(code+': invalid format token '+key)
 privacy=json.loads(subprocess.check_output(['plutil','-convert','json','-o','-',str(folder/'InfoPlist.strings')]))
 if set(privacy)!={'NSCameraUsageDescription','NSMicrophoneUsageDescription','NSPhotoLibraryAddUsageDescription'} or not all(privacy.values()):errors.append(code+': missing privacy copy')
# SwiftSyntax comes from the installed Xcode toolchain, no downloaded parser.
developer=Path(subprocess.check_output(['xcode-select','-p'],text=True).strip())
host=developer/'Toolchains/XcodeDefault.xctoolchain/usr/lib/swift/host'
sdk=subprocess.check_output(['xcrun','--sdk','macosx','--show-sdk-path'],text=True).strip()
with tempfile.TemporaryDirectory(prefix='tora-localization-audit-') as temporary:
 temporary=Path(temporary);binary=temporary/'inventory';inventory=temporary/'source.json'
 subprocess.run(['xcrun','swiftc','-sdk',sdk,'-target',platform.machine()+'-apple-macosx14.0','-I',str(host),'-L',str(host),'-Xlinker','-rpath','-Xlinker',str(host),str(ROOT/'ios/scripts/localization-inventory.swift'),'-o',str(binary)],check=True,capture_output=True)
 subprocess.run([str(binary),str(ROOT/'ios/Covey'),str(inventory)],check=True)
 def decode(s):
  return re.sub(r'\\(u\{[0-9a-fA-F]+\}|[nrt0"\x27\\])',lambda m:chr(int(m[1][2:-1],16)) if m[1].startswith('u{') else {'n':'\n','r':'\r','t':'\t','0':'\0','"':'"',"'":"'",'\\':'\\'}[m[1]],s)
 for row in json.loads(inventory.read_text()):
  source=Path(row['file']).read_bytes();prefix=source[:row['start']].rstrip()
  if prefix.endswith((b'L10n.text(', b'L10n.runtime(', b'menuAction(')):
   key=decode(row['key'])
   if row['arguments']:key=re.sub(r'%(?!\d+\$@)','%%',key)
   if key not in manifest:errors.append(Path(row['file']).name+': unregistered '+key)
 if errors:
  print('\n'.join(errors));raise SystemExit(1)
print(json.dumps({'languages':len(codes),'keys_per_language':len(manifest),'privacy_tables':len(codes),'swift_keys':'PASS','formats':'PASS'}))
