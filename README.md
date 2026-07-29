# uv-offline-bundler

在联网的 Linux x86_64 构建机上，把指定版本的 `uv` 和 uv 管理的 CPython
运行时打成客户可离线安装的压缩包。

客户解压后运行安装脚本，Python 仍然安装到 uv 的标准 managed Python 目录；
压缩包只是临时充当 `uv python install` 的本地镜像。安装完成后，符合该版本要求的
`uv run` / `uv sync` 不会再下载 Python。

## 支持范围

- 构建机：Linux x86_64
- 客户端：Windows x64、Linux x64 glibc
- Python：CPython default variant
- 安装方式：当前用户，无需管理员/root 权限
- 不包含项目依赖；项目依赖继续使用项目配置的 index

## 快速使用

交互式构建：

```bash
bash builder/build-bundle.sh
```

构建 Windows 和 Linux 两个平台：

```bash
bash builder/build-bundle.sh \
  --python 3.12 \
  --target all \
  --output dist/uv-offline \
  --yes
```

`3.12` 会在构建时解析并锁定为当前 uv 支持的最新补丁版本。也可以直接指定
`3.12.13`。默认打包构建机当前安装的 uv 版本；可用 `--uv-version` 指定其他版本。

查看参数：

```bash
bash builder/build-bundle.sh --help
```

仅解析版本和打印将下载的文件，不生成压缩包：

```bash
bash builder/build-bundle.sh --python 3.12 --target all --dry-run
```

## 客户安装

Windows：解压 ZIP 后双击 `install.bat`。

Linux：

```bash
unzip uv-python-*-linux-x64-glibc.zip
bash install.sh
```

安装器会：

1. 验证压缩包内全部文件的 SHA-256。
2. 把 `uv` / `uvx` 安装到 `~/.local/bin`。
3. 调用 `uv python install <精确版本> --mirror file://...`。
4. 让 uv 把 CPython 安装到自己的 managed Python 目录。
5. 调用 `uv python update-shell` 并验证实际 Python 版本。

安装脚本不会永久配置本地镜像，也不会创建无版本号的 `python` / `python3`
别名，避免覆盖客户已有的 Python。客户重新打开终端后即可直接执行 `uv`。

如果项目要求其他 Python 版本，uv 仍会尝试下载那个版本。应确保构建时选择的版本
满足项目的 `requires-python` 或 `.python-version`。

## 测试

仓库包含 `.github/workflows/offline-install.yml`，会先在 Ubuntu 构建 Windows/Linux
离线包，再分别在 `windows-latest` 和 `ubuntu-latest` 中执行客户安装器。安装后测试会
删除包内 Python 归档和 uv 缓存，启用 `UV_OFFLINE=1` 与 only-managed Python，最后
在新的 CI step 中直接运行：

```bash
uv run --offline --no-project --python <version> python -c '<smoke code>'
```

这同时验证用户 PATH、uv-managed Python 发现，以及运行阶段没有重新下载 Python。

无需下载的静态测试：

```bash
bash tests/run.sh
```

校验已经生成的压缩包：

```bash
bash tests/validate-bundle.sh dist/uv-offline/uv-python-*.zip
```

在隔离的临时 HOME 中真实安装 Linux 离线包：

```bash
bash tests/test-linux-install.sh path/to/uv-python-*-linux-x64-glibc.zip
```

## 构建依赖

- `bash`
- `curl`
- `jq`
- `tar`
- `unzip`
- `7z`
- `sha256sum`
- `uv`
- 可选：`whiptail`，用于 TUI；缺少时回退到普通终端交互

下载文件会缓存在 `.cache/downloads/`，重复构建相同版本时不会再次下载。可通过
`UV_BUNDLER_CACHE_DIR` 改变缓存目录。
