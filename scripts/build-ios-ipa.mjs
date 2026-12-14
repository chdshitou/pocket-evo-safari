#!/usr/bin/env node
import { execFileSync } from 'node:child_process';
import { existsSync } from 'node:fs';
import { copyFile, mkdir, readFile, rm, stat, writeFile } from 'node:fs/promises';
import { resolve } from 'node:path';
import { fileURLToPath } from 'node:url';

const root = resolve(fileURLToPath(new URL('..', import.meta.url)));
const iosProjectDir = resolve(root, 'ios/Pocket Evo');
const iosXcprojPath = resolve(iosProjectDir, 'Pocket Evo.xcodeproj/project.xcproj');
const macHandlerPath = resolve(root, 'Pocket Evo 站点导入/Pocket Evo 站点导入 Extension/SafariWebExtensionHandler.swift');
const iosHandlerPath = resolve(iosProjectDir, 'Pocket Evo Extension/SafariWebExtensionHandler.swift');
const buildRoot = resolve(root, 'Build/iOS');
const derivedData = resolve(buildRoot, 'DerivedData');
const project = 'Pocket Evo.xcodeproj';
const scheme = 'Pocket Evo';

const fullXcodebuild = '/Applications/Xcode.app/Contents/Developer/usr/bin/xcodebuild';
let xcodebuild = process.env.XCODEBUILD_PATH || 'xcodebuild';
try {
  const developerDir = execFileSync('xcode-select', ['-p'], { encoding: 'utf8' }).trim();
  if (developerDir.endsWith('/CommandLineTools') && existsSync(fullXcodebuild)) xcodebuild = fullXcodebuild;
} catch {
  if (existsSync(fullXcodebuild)) xcodebuild = fullXcodebuild;
}

const version = (await readFile(resolve(root, 'VERSION'), 'utf8')).trim();
if (!/^\d+\.\d+\.\d+$/.test(version)) {
  throw new Error(`VERSION 格式无效：${version}`);
}

// 1. 同步 iOS 工程版本号（不改动 macOS 工程）
const xcprojContent = await readFile(iosXcprojPath, 'utf8');
const updatedXcproj = xcprojContent.replace(/("MARKETING_VERSION":\s*")[^"]+("\s*,?)/g, `$1${version}$2`);
if (updatedXcproj !== xcprojContent) {
  await writeFile(iosXcprojPath, updatedXcproj, 'utf8');
}

// 2. 同步原生网络桥接 Handler（只读 macOS 源文件，写入 iOS 工程）
await copyFile(macHandlerPath, iosHandlerPath);

// 3. 编译无签名 iOS Release 产物
execFileSync(xcodebuild, [
  '-project', project,
  '-scheme', scheme,
  '-configuration', 'Release',
  '-sdk', 'iphoneos',
  '-destination', 'generic/platform=iOS',
  '-derivedDataPath', derivedData,
  'CODE_SIGNING_ALLOWED=NO',
  'CODE_SIGNING_REQUIRED=NO',
  'CODE_SIGN_IDENTITY=',
  'DEVELOPMENT_TEAM=',
  'build',
], { cwd: iosProjectDir, stdio: 'inherit' });

// 4. 核验产物结构、版本号与 Bundle ID 父子前缀关系
const appPath = resolve(derivedData, 'Build/Products/Release-iphoneos/Pocket Evo.app');
const extPath = resolve(appPath, 'PlugIns/Pocket Evo Extension.appex');
if (!existsSync(appPath) || !existsSync(extPath)) {
  throw new Error(`未找到编译产物或扩展插件：app=${appPath}, ext=${extPath}`);
}

const readPlistKey = (plistPath, key) =>
  execFileSync('plutil', ['-extract', key, 'raw', '-o', '-', plistPath], { encoding: 'utf8' }).trim();

const appInfoPlist = resolve(appPath, 'Info.plist');
const extInfoPlist = resolve(extPath, 'Info.plist');
const appVersion = readPlistKey(appInfoPlist, 'CFBundleShortVersionString');
const extVersion = readPlistKey(extInfoPlist, 'CFBundleShortVersionString');
const appBundleId = readPlistKey(appInfoPlist, 'CFBundleIdentifier');
const extBundleId = readPlistKey(extInfoPlist, 'CFBundleIdentifier');

if (appVersion !== version || extVersion !== version) {
  throw new Error(`iOS 产物版本不一致：VERSION=${version}, App=${appVersion}, Extension=${extVersion}`);
}
if (!extBundleId.startsWith(`${appBundleId}.`)) {
  throw new Error(`Bundle ID 前缀不匹配：App=${appBundleId}, Extension=${extBundleId}`);
}

// 5. 打包未签名 .ipa（供全能签等工具重签安装）
const payloadDir = resolve(buildRoot, 'Payload');
const ipaPath = resolve(buildRoot, `Pocket-Evo-iOS-${version}-unsigned.ipa`);
await rm(payloadDir, { recursive: true, force: true });
await rm(ipaPath, { force: true });
await mkdir(payloadDir, { recursive: true });
execFileSync('cp', ['-R', appPath, payloadDir]);
execFileSync('zip', ['-qr', ipaPath, 'Payload'], { cwd: buildRoot });
await rm(payloadDir, { recursive: true, force: true });

const ipaStat = await stat(ipaPath);
const sizeMB = (ipaStat.size / (1024 * 1024)).toFixed(2);
console.log(`\niOS 未签名 IPA 构建完成：`);
console.log(`- 文件：${ipaPath} (${sizeMB} MB)`);
console.log(`- 版本：${version}`);
console.log(`- 主 App Bundle ID：${appBundleId}`);
console.log(`- 扩展 Bundle ID：${extBundleId}`);
