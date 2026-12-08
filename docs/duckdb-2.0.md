# DuckDB 2.0 工具链（MyTable 的联合查询底座）

`vendor/duckdb` 里的 `duckdb.dll` 是从 **DuckDB v2.0.1** 源码树
（`D:\myProject\zig\duckdb-ext\duckdb-2.0.1`）构建的，静态链入六个扩展。
重建跑 `D:\myProject\zig\build-duckdb2.sh`（构建目录 `build-duckdb201/`，
只构建 `duckdb` 共享目标，产物在 `build-duckdb201/src/Release/`；
把 `duckdb.dll` / `duckdb.lib` 拷回 `MyTable/vendor/duckdb/`，
`duckdb.h` 等头文件同步自 `duckdb-2.0.1/src/include/`）。

这些二进制**不入库**：版本、扩展钉版和 SHA-256 固定在
`vendor/vendor.lock.json`。协作者用 `node scripts/vendor.mjs fetch` 下载并
校验（发布在仓库的 `vendor-duckdb-2.0.1` release），`check` 校验工作区，
维护者改完构建后用 `pack` 重新打包压缩包。

2.0.1 是官方发布的源码 tarball。扩展源码不在 tarball 里，按官方 CI 钉版
逐个下载后以 in-tree 方式放到 `duckdb-2.0.1/extension/<name>/`，由
`extension/extension_config_local.cmake` 加载，末尾
`duckdb_extension_statically_link(...)` 声明静态链入
（v2.0 不再默认把 load 的扩展链进 dll）。

## 扩展与钉版

| 扩展 | 来源 | 版本钉子 | 依赖 |
| --- | --- | --- | --- |
| elasticsearch | github.com/tlinhart/duckdb-elasticsearch | main（沿用 2.0.0 树中的副本） | libcurl（`curl-install`，Schannel） |
| mysql_scanner | github.com/duckdb/duckdb-mysql | `e04d8ee`（2.0.1 CI 钉版） | 预编译 libmariadb（`mariadb-install`，CMakeLists 已打补丁硬编码路径） |
| postgres_scanner | github.com/duckdb/duckdb-postgres | `8b9d0bb`（2.0.1 CI 钉版） | vcpkg libpq + OpenSSL |
| httpfs | github.com/duckdb/duckdb-httpfs | `f71cfdb`（2.0.1 CI 钉版） | vcpkg OpenSSL + libcurl |
| excel | github.com/duckdb/duckdb-excel | `81bb84b`（2.0.1 CI 钉版） | vcpkg expat / zlib / minizip-ng |
| json | duckdb-2.0.1 树内 | v2.0.1 | 无 |

钉版 commit 的权威出处：duckdb v2.0.1 源码树里的
`.github/config/extensions/{httpfs,excel,postgres_scanner,mysql_scanner}.cmake`
（官方 CI 为该版本钉的 GIT_TAG）。升级 DuckDB 版本时，先从新源码树拿
对应钉版再换扩展源码。

mysql_scanner 与 postgres_scanner 共用 `database-connector` 子模块
（v2.0.1 钉版 `c305670b5729cc6dbda8d395eeb63b4d1487c064`）。扩展 tarball
不含子模块，需要额外 fetch 并分别放进两个扩展目录；mysql 的
`CMakeLists.txt` 已改为指向预编译 MariaDB 的绝对路径（静态 + loadable 都
链接），postgres 的 `CMakeLists.txt` 额外链接 vcpkg libpq 的
`pgport.lib` / `pgcommon.lib`。

## 第三方依赖（vcpkg，x64-windows-static-md）

`duckdb-ext/vcpkg`（注意：该目录是从 zip 解开的，缺 `.vcpkg-root`
标记文件，首次使用要 `touch .vcpkg-root`）：

```sh
cd duckdb-ext/vcpkg
VCPKG_ROOT=$PWD ./vcpkg.exe install openssl expat zlib minizip-ng \
  --triplet x64-windows-static-md
# libpq 走 postgres_scanner 自带的 overlay port：
VCPKG_ROOT=$PWD ./vcpkg.exe install libpq --triplet x64-windows-static-md \
  --overlay-ports ../duckdb-2.0.1/extension/postgres_scanner/vcpkg_ports
```

static-md triplet = 静态库 + 动态 CRT（/MD），与 duckdb.dll 的 MSVC
Release 构建匹配，不新增运行时 DLL。`libcurl` 是单独预编译的静态库
（`curl-install`，Schannel 后端）；`libcurl.dll` 与 `libmariadb.dll` 仍作为
运行时 DLL 和 duckdb.dll 一起放在 `vendor/duckdb/bin/`，再安装到
`zig-out/bin/`。

## 构建注意事项

- **构建目录不可复用**：`build-duckdb201` 是针对当前 2.0.1 源码树配置的。
  换源码树后必须删除重建；旧目录里的目标文件混入新源码会产生
  `unresolved external symbol`（`SchemaScanFilters`、`SeekScan` 等）。
- 只构建共享目标：`cmake --build build-duckdb201 --config Release
  --target duckdb --parallel`。MyTable 不发布 loadable `*_extension.dll`，
  构建全部目标只会增加失败面。
- 共享链接参数含 `/FORCE:MULTIPLE`：mysql 与 postgres 扫描器各自编译了
  一份内容相同的 `database-connector`，链接器会报重复符号（LNK4006）。
  这不影响运行，取其中一份即可。
- `DUCKDB_VERSION=v2.0.1` 必须显式传给 cmake，否则
  `duckdb_library_version()` 报告的是 `v2.0.1-dev...`。

## 网络受限环境下的预缓存

本机访问 github.com 的 `releases/download` 与部分 `archive` 路径不稳定，
vcpkg 内置下载器会超时。对策：按 vcpkg 日志给出的缓存文件名
（`downloads/` 下的确切名字，工具包是 `<sha8>-<名>` 格式）用可用的
通道预先放好，vcpkg 校验哈希后直接使用：

| 包 | 实际可用通道 |
| --- | --- |
| cmake / ninja / 7zip / 7zr / winflexbison | github archive 可达时直连；否则 ghproxy.net 镜像 |
| strawberry perl | **strawberryperl.com 官网**（哈希与 GitHub release 一致，220MB+，下载慢，校验 sha512 前 8 位 e37c541b） |
| openssl/xz/zlib/zstd/minizip-ng 源码 | codeload.github.com 的 commit/tag tarball |
| jom（openssl 并行构建） | download.qt.io 直连 |

构建耗时大头：openssl（首次 ~15 分钟）、duckdb 本体 + 六扩展
（VS2022 全量 ~30 分钟起，有二进制缓存时增量）。

## 与 1.5.6 的差异备忘

- C API（duckdb.h）：`duckdb_result` / `duckdb_string_t` / `DUCKDB_TYPE`
  枚举与 1.5.6 完全一致，`duckdb_c.zig` 手写绑定原样可用。
  2.0.0 → 2.0.1 的头文件只有注释变化，ABI 不变。
- `duckdb_extension_load(... DONT_LINK)` 已移除：静态链接必须显式
  `duckdb_extension_statically_link(...)` 或 `-DSTATICALLY_LINK_EXTENSIONS=`。
- `BUILD_EXTENSIONS` 变量不再存在，扩展集完全由 EXTERNAL_EXTENSION_FILES
  指向的配置文件决定。
- Doris 复用 mysql_scanner（MySQL 协议，FE 端口 9030）。
- ES 扩展带 filter/projection/limit 下推（WHERE 翻译成 Query DSL）。

## C API 行为差异（已在 engine 层适配）

- `duckdb_value_varchar` 在 2.0 里返回**结果内部指针**（不再是堆分配）：
  不得对它调 `duckdb_free`，`duckdb_destroy_result` 会统一释放。
  `src/engine/engine.zig` 已去掉对应的 free 调用。
- `duckdb_column_name` 在 2.0.0 里返回临时 `std::string` 的 `c_str()`
  （上游缺陷）；2.0.1 改为返回结果内部 `Identifier` 的引用，取值后
  `dupe` 安全，engine 现有逻辑无需改动。
- `Completion.message`（engine 层）是借用值（worker 线程本地），调用方
  不得释放；`check.zig` 的 engineRun 已按此约定处理。
- mysql 与 postgres 扫描器各编译一份 `database-connector`，符号重复，
  duckdb.dll 链接加了 `/FORCE:MULTIPLE`（两份代码相同，取其一）。

## 验证

```sh
cd MyTable
zig build mytable-check   # 含 MYTABLE_DUCKDB_VERSION_OK v2.0.1
zig build gallery-check
zig build test
```

`duckdb-ext/vendor-duckdb-2.0.0/` 保留了升级前的 dll/lib/头文件，回滚时
直接拷回 `vendor/duckdb/` 即可。

## Linux（Ubuntu 26.04，Wayland）

Linux 不重建 DuckDB 本体，而是使用 **官方 v2.0.1 Linux 共享库** +
钉版的 **loadable extensions**：

- `duckdb-shared-libs-linux-amd64.tar.gz` → `vendor/duckdb/libduckdb.so`
- `extensions.duckdb.org/v2.0.1/linux_amd64/`
  - `httpfs`
  - `mysql_scanner`
  - `postgres_scanner`
  - `excel`
- `json` / `parquet` / `icu` 已静态内置于官方共享库。

`scripts/vendor.mjs fetch` 在 Linux 上自动下载并校验这些文件；文件哈希
固定在 `vendor/vendor.lock.json` 的 `duckdb.linux.files`。运行时
`src/engine/engine.zig` 会：

```sql
SET extension_directory='<exe_dir>/extensions'; -- 安装后是 /usr/lib/mytable/extensions
LOAD httpfs;
LOAD mysql_scanner;
LOAD postgres_scanner;
LOAD excel;
```

安装目录结构：

```
/usr/lib/mytable/
  libduckdb.so
  extensions/v2.0.1/linux_amd64/*.duckdb_extension
```

**Elasticsearch**：`duckdb-elasticsearch` 目前没有 DuckDB 2.0.1 Linux
预编译包，其最新源码使用的新版 DuckDB C++ API 与 2.0.1 不兼容，因此
Linux 包暂不含该扩展；Windows 构建仍保留。若需要，可针对 2.0.1 单独
打补丁编译后放入同一扩展目录，并把文件名加入
`src/engine/engine.zig` 的 `LOAD` 列表。
