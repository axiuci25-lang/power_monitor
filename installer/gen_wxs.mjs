// 按 build/windows/x64/runner/Release 的实际文件生成 MSI 打包清单。
// 用法（项目根目录）：node installer/gen_wxs.mjs
// 组件 GUID 由相对路径派生，重复生成不会改变 GUID，升级安装才不会被当成另一套组件。
import { createHash } from 'node:crypto';
import { readdirSync, statSync, writeFileSync } from 'node:fs';
import { join, posix, relative, sep } from 'node:path';

const PAYLOAD = 'build/windows/x64/runner/Release';
const ICON = 'windows/runner/resources/app_icon.ico';
const UPGRADE_CODE = '8f1c2b54-6d3a-4e57-9c8b-1a2f3d4e5a60';
const PRODUCT_NAME = '实时功耗监控';
const SHORTCUT_NAME = '实时功耗监控';

function uuidFrom(text) {
  const h = createHash('sha1').update(`power_monitor:${text}`).digest();
  h[6] = (h[6] & 0x0f) | 0x50;
  h[8] = (h[8] & 0x3f) | 0x80;
  const s = h.subarray(0, 16).toString('hex');
  return `{${s.slice(0, 8)}-${s.slice(8, 12)}-${s.slice(12, 16)}-${s.slice(16, 20)}-${s.slice(20, 32)}}`.toUpperCase();
}

function walk(dir, out = []) {
  for (const name of readdirSync(dir)) {
    const full = join(dir, name);
    if (statSync(full).isDirectory()) walk(full, out);
    else out.push(full);
  }
  return out;
}

const files = walk(PAYLOAD).map((f) => relative(PAYLOAD, f).split(sep).join('/')).sort();
// 目录集合必须包含所有中间层级，否则 MSI 里会缺一层目录、文件落到错误路径。
const dirs = [...new Set(files.flatMap((f) => {
  const parts = posix.dirname(f).split('/').filter((p) => p !== '.');
  return parts.map((_, i) => parts.slice(0, i + 1).join('/'));
}))].sort();

const dirIds = new Map([['.', 'INSTALLFOLDER']]);
for (const d of dirs) dirIds.set(d, 'D_' + d.replace(/[^A-Za-z0-9]/g, '_'));

const esc = (s) => s.replace(/&/g, '&amp;').replace(/"/g, '&quot;').replace(/</g, '&lt;').replace(/>/g, '&gt;');

// 目录树：MSI 的 Directory 必须按真实层级嵌套，否则文件会落到错误的安装路径。
const tree = { name: '', id: 'INSTALLFOLDER', children: new Map() };
for (const d of dirs) {
  let node = tree;
  for (const part of d.split('/')) {
    const path = node.id === 'INSTALLFOLDER' ? part : `${node.path}/${part}`;
    if (!node.children.has(part)) {
      node.children.set(part, { name: part, id: dirIds.get(path), path, children: new Map() });
    }
    node = node.children.get(part);
  }
}

function emitDirs(node, indent) {
  let out = '';
  for (const child of node.children.values()) {
    out += `${indent}<Directory Id="${child.id}" Name="${esc(child.name)}">\n`;
    out += emitDirs(child, indent + '  ');
    out += `${indent}</Directory>\n`;
  }
  return out;
}

let xml = `<?xml version="1.0" encoding="utf-8"?>
<Wix xmlns="http://wixtoolset.org/schemas/v4/wxs">
  <Package Name="${esc(PRODUCT_NAME)}" Manufacturer="pcxx" Version="1.0.0.0"
           UpgradeCode="${UPGRADE_CODE}" Scope="perMachine" InstallerVersion="500"
           Language="2052" Codepage="936">
    <MajorUpgrade DowngradeErrorMessage="已安装更高版本，请先卸载。" />
    <MediaTemplate EmbedCab="yes" />
    <Icon Id="AppIcon" SourceFile="${ICON}" />

    <StandardDirectory Id="ProgramFiles64Folder">
      <Directory Id="INSTALLFOLDER" Name="power_monitor">
${emitDirs(tree, '        ')}      </Directory>
    </StandardDirectory>
    <StandardDirectory Id="ProgramMenuFolder" />

    <ComponentGroup Id="AppFiles">
`;
files.forEach((rel, i) => {
  const dir = posix.dirname(rel);
  const id = `C${String(i).padStart(3, '0')}`;
  const isExe = rel === 'power_monitor.exe';
  xml += `      <Component Id="${id}" Directory="${dirIds.get(dir)}" Guid="${uuidFrom(rel)}">
        <File Id="F${String(i).padStart(3, '0')}" Source="${PAYLOAD}/${rel}" KeyPath="yes" />`;
  if (isExe) {
    xml += `
        <Shortcut Id="StartMenuShortcut" Directory="ProgramMenuFolder" Name="${esc(SHORTCUT_NAME)}"
                  Icon="AppIcon" WorkingDirectory="INSTALLFOLDER" Advertise="no" />`;
  }
  xml += `\n      </Component>\n`;
});
xml += `    </ComponentGroup>

    <Feature Id="Main" Title="${esc(PRODUCT_NAME)}">
      <ComponentGroupRef Id="AppFiles" />
    </Feature>
  </Package>
</Wix>
`;

writeFileSync('installer/power_monitor.wxs', xml, 'utf8');
console.log(`已生成 installer/power_monitor.wxs：${files.length} 个文件、${dirs.length} 个子目录`);
