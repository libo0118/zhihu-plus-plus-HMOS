import { createHash } from 'node:crypto';
import { execFileSync } from 'node:child_process';
import { copyFileSync, existsSync, mkdirSync, readFileSync, statSync, writeFileSync } from 'node:fs';
import { basename, join, resolve } from 'node:path';

function parseArgs(argv) {
  const options = {
    hap: 'entry/build/default/outputs/default/entry-default-unsigned.hap',
    outDir: 'dist',
    buildMode: (process.env.BUILD_MODE || 'release').trim(),
    appJson: 'AppScope/app.json5',
    expectedTargetApi: 26,
    expectedCompatibleApi: 23,
  };

  for (let i = 0; i < argv.length; i += 1) {
    const arg = argv[i];
    const next = () => {
      i += 1;
      if (i >= argv.length) {
        throw new Error(`参数 ${arg} 缺少取值`);
      }
      return argv[i];
    };

    switch (arg) {
      case '--hap':
        options.hap = next();
        break;
      case '--out-dir':
        options.outDir = next();
        break;
      case '--build-mode':
        options.buildMode = next().trim();
        break;
      case '--app-json':
        options.appJson = next();
        break;
      case '--expected-target-api':
        options.expectedTargetApi = Number.parseInt(next(), 10);
        break;
      case '--expected-compatible-api':
        options.expectedCompatibleApi = Number.parseInt(next(), 10);
        break;
      default:
        throw new Error(`未知参数：${arg}`);
    }
  }

  if (options.buildMode !== 'release' && options.buildMode !== 'debug') {
    throw new Error(`--build-mode 必须是 release 或 debug，实际为：${options.buildMode}`);
  }
  if (!Number.isInteger(options.expectedTargetApi) || options.expectedTargetApi <= 0) {
    throw new Error(`--expected-target-api 非法：${options.expectedTargetApi}`);
  }
  if (!Number.isInteger(options.expectedCompatibleApi) || options.expectedCompatibleApi <= 0) {
    throw new Error(`--expected-compatible-api 非法：${options.expectedCompatibleApi}`);
  }

  return options;
}

function readExpectedAppMetadata(appJsonPath) {
  const raw = readFileSync(appJsonPath, 'utf8');
  const bundleNameMatch = raw.match(/"bundleName"\s*:\s*"([^"]+)"/);
  const versionNameMatch = raw.match(/"versionName"\s*:\s*"([^"]+)"/);
  const versionCodeMatch = raw.match(/"versionCode"\s*:\s*(\d+)/);

  if (!bundleNameMatch || !versionNameMatch || !versionCodeMatch) {
    throw new Error(`无法从 ${appJsonPath} 解析 bundleName / versionName / versionCode`);
  }

  return {
    bundleName: bundleNameMatch[1],
    versionName: versionNameMatch[1],
    versionCode: Number(versionCodeMatch[1]),
  };
}

function inspectHapArchive(hapPath) {
  const pyScript = `
import json
import sys
import zipfile

hap_path = sys.argv[1]
with zipfile.ZipFile(hap_path, 'r') as zf:
    bad_member = zf.testzip()
    if bad_member is not None:
        raise SystemExit(f"ZIP CRC check failed on entry: {bad_member}")
    names = zf.namelist()
    name_set = set(names)
    result = {
        "entryCount": len(names),
        "hasModulesAbc": "ets/modules.abc" in name_set,
        "hasResourcesIndex": "resources.index" in name_set,
        "hasModuleJson": "module.json" in name_set,
        "hasPackInfo": "pack.info" in name_set,
        "sourceMapEntries": [n for n in names if n.startswith("ets/") and n.endswith(".map")],
        "moduleJson": json.loads(zf.read("module.json").decode("utf-8")) if "module.json" in name_set else None,
        "packInfo": json.loads(zf.read("pack.info").decode("utf-8")) if "pack.info" in name_set else None,
    }
print(json.dumps(result, ensure_ascii=False))
`;

  const output = execFileSync('python3', ['-c', pyScript, hapPath], {
    encoding: 'utf8',
    maxBuffer: 16 * 1024 * 1024,
  });
  return JSON.parse(output);
}

function sha256File(filePath) {
  const hash = createHash('sha256');
  hash.update(readFileSync(filePath));
  return hash.digest('hex');
}

function tryReadGitSha() {
  if (process.env.GITHUB_SHA) {
    return process.env.GITHUB_SHA;
  }
  try {
    return execFileSync('git', ['rev-parse', 'HEAD'], { encoding: 'utf8' }).trim();
  } catch {
    return null;
  }
}

function main() {
  const options = parseArgs(process.argv.slice(2));
  const hapPath = resolve(options.hap);
  const outDir = resolve(options.outDir);
  const appJsonPath = resolve(options.appJson);

  if (!existsSync(hapPath)) {
    throw new Error(`未找到未签名 HAP：${hapPath}`);
  }
  const hapStat = statSync(hapPath);
  if (!hapStat.isFile() || hapStat.size === 0) {
    throw new Error(`未签名 HAP 无效或为空：${hapPath}`);
  }

  const expected = readExpectedAppMetadata(appJsonPath);
  const archive = inspectHapArchive(hapPath);

  if (!archive.hasModuleJson) {
    throw new Error(`HAP 缺少 module.json：${hapPath}`);
  }
  if (!archive.hasModulesAbc) {
    throw new Error(`HAP 缺少 ets/modules.abc：${hapPath}`);
  }
  if (!archive.hasResourcesIndex) {
    throw new Error(`HAP 缺少 resources.index：${hapPath}`);
  }
  if (!archive.hasPackInfo) {
    throw new Error(`HAP 缺少 pack.info：${hapPath}`);
  }

  const app = archive.moduleJson?.app;
  if (!app) {
    throw new Error(`module.json 缺少 app 字段：${hapPath}`);
  }
  if (app.bundleName !== expected.bundleName) {
    throw new Error(`bundleName 不匹配：HAP=${app.bundleName}，期望=${expected.bundleName}`);
  }
  if (app.versionName !== expected.versionName || Number(app.versionCode) !== expected.versionCode) {
    throw new Error(
      `版本不匹配：HAP=${app.versionName}/${app.versionCode}，期望=${expected.versionName}/${expected.versionCode}`,
    );
  }
  if (app.buildMode !== options.buildMode) {
    throw new Error(`buildMode 不匹配：HAP=${app.buildMode}，期望=${options.buildMode}`);
  }
  const expectedDebug = options.buildMode === 'debug';
  if (app.debug !== expectedDebug) {
    throw new Error(`debug 标记不匹配：HAP=${app.debug}，期望=${expectedDebug}`);
  }

  const packApp = archive.packInfo?.summary?.app;
  const packModule = archive.packInfo?.summary?.modules?.[0];
  if (!packApp || !packModule?.apiVersion) {
    throw new Error(`pack.info 缺少 summary.app 或 summary.modules[0].apiVersion：${hapPath}`);
  }
  if (packApp.bundleName !== expected.bundleName) {
    throw new Error(`pack.info bundleName 不匹配：${packApp.bundleName}，期望=${expected.bundleName}`);
  }
  if (
    packModule.apiVersion.target !== options.expectedTargetApi ||
    packModule.apiVersion.compatible !== options.expectedCompatibleApi
  ) {
    throw new Error(
      `API 版本不匹配：target=${packModule.apiVersion.target}, compatible=${packModule.apiVersion.compatible}，` +
        `期望 target=${options.expectedTargetApi}, compatible=${options.expectedCompatibleApi}`,
    );
  }

  if (options.buildMode === 'release' && archive.sourceMapEntries.length > 0) {
    throw new Error(`Release 未签名 HAP 不应包含源码/符号映射：${archive.sourceMapEntries.join(', ')}`);
  }

  const outputName = `ZhihuPlusPlus-HMOS-v${expected.versionName}-${options.buildMode}-unsigned.hap`;
  mkdirSync(outDir, { recursive: true });
  const outputPath = join(outDir, outputName);
  copyFileSync(hapPath, outputPath);

  const sourceSha256 = sha256File(hapPath);
  const outputSha256 = sha256File(outputPath);
  if (sourceSha256 !== outputSha256) {
    throw new Error(`复制产物 SHA-256 不一致：源=${sourceSha256}，目标=${outputSha256}`);
  }

  const shaSumsPath = join(outDir, 'SHA256SUMS.txt');
  writeFileSync(shaSumsPath, `${outputSha256}  ${outputName}\n`, 'utf8');

  const buildInfo = {
    fileName: outputName,
    sourceFile: basename(hapPath),
    sha256: outputSha256,
    sizeBytes: hapStat.size,
    bundleName: app.bundleName,
    versionName: app.versionName,
    versionCode: Number(app.versionCode),
    buildMode: app.buildMode,
    debug: app.debug,
    targetApiVersion: packModule.apiVersion.target,
    compatibleApiVersion: packModule.apiVersion.compatible,
    compileSdkVersion: app.compileSdkVersion ?? null,
    entryCount: archive.entryCount,
    sourceMapEntries: archive.sourceMapEntries.length,
    gitSha: tryReadGitSha(),
    gitRef: process.env.GITHUB_REF || null,
    nodeVersion: process.version,
    builtAt: new Date().toISOString(),
  };

  const buildInfoPath = join(outDir, 'build-info.json');
  writeFileSync(buildInfoPath, `${JSON.stringify(buildInfo, null, 2)}\n`, 'utf8');

  console.log(`校验通过：${outputPath}`);
  console.log(`  Bundle: ${buildInfo.bundleName}`);
  console.log(`  Version: ${buildInfo.versionName} (${buildInfo.versionCode})`);
  console.log(`  Mode: ${buildInfo.buildMode} (debug=${buildInfo.debug})`);
  console.log(`  API: target=${buildInfo.targetApiVersion}, compatible=${buildInfo.compatibleApiVersion}`);
  console.log(`  Entries: ${buildInfo.entryCount}, ets/*.map: ${buildInfo.sourceMapEntries}`);
  console.log(`  Size: ${buildInfo.sizeBytes} bytes`);
  console.log(`  SHA-256: ${buildInfo.sha256}`);
}

try {
  main();
} catch (error) {
  console.error(`[verify-unsigned-hap] ${error instanceof Error ? error.message : String(error)}`);
  process.exit(1);
}
