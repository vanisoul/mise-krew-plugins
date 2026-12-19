# mise-krew-plugins

[![test](https://github.com/vanisoul/mise-krew-plugins/actions/workflows/test.yml/badge.svg)](https://github.com/vanisoul/mise-krew-plugins/actions/workflows/test.yml)

以 [mise package manager plugin](https://mise.jdx.dev/package-plugin-development.html) 規格封裝的 [Krew](https://krew.sigs.k8s.io) 插件管理器。透過 `[bootstrap.packages]` 宣告 kubectl 插件，由 mise 負責安裝、升級與清理。

實際操作全部交給 Krew 本身的 `kubectl krew` CLI，插件仍存放在 Krew 自己的目錄（`$KREW_ROOT`，預設 `~/.krew`），mise 不另外保存插件檔案。

## 需求

- mise：已在 2026.12.6 測試（需支援 package manager plugin）
- Krew：已在 v0.5.0 測試；最低需要 v0.4.0（自訂 index 與 `--no-update-index`）。`kubectl-krew` 需在 `PATH` 上，或列在全域 `[tools]`；專案層級的 `[tools]` 不會傳給 hook
- hook 只執行 `kubectl-krew`，不需要 `kubectl`。Krew 更新 index 時會呼叫 `git`，請自行安裝
- 平台：macOS、Linux

## 安裝

```toml
# ~/.config/mise/config.toml
[bootstrap.plugins]
krew = "https://github.com/vanisoul/mise-krew-plugins#v0.1.0"
```

```sh
mise bootstrap plugins apply
```

或不寫入設定、直接安裝：

```sh
mise plugins install package:krew 'https://github.com/vanisoul/mise-krew-plugins#v0.1.0'
```

`#v0.1.0` 鎖定發行 tag；不加 `#` 時會取用預設分支。改用新版本時，修改 tag 後執行 `mise plugins install --force krew`，或以 `mise plugins update krew#<新 tag>` 更新。

## 使用

套件名稱就是 `kubectl krew install` 接受的名稱：

- 預設 index（[krew-index](https://github.com/kubernetes-sigs/krew-index)）的插件直接寫名稱，例如 `krew:resource-capacity`
- 自訂 index 的插件寫成 `INDEX/NAME`，例如 `krew:company/my-plugin`。自訂 index 需先以 `kubectl krew index add company <git-url>` 加入，插件不會代為新增 index

```sh
mise bootstrap packages use -g krew:resource-capacity
mise bootstrap packages use -g krew:company/my-plugin
```

對應的設定：

```toml
[bootstrap.packages]
"krew:resource-capacity" = "latest"
"krew:company/my-plugin" = "latest"
```

常用指令：

```sh
mise bootstrap packages status                 # 檢查狀態（唯讀，不執行 kubectl-krew）
mise bootstrap packages apply                  # 補裝缺少的插件
mise bootstrap packages upgrade                # 升級本批次中 index 有新版的插件
mise bootstrap packages prune --manager krew   # 移除由 mise 安裝、且已不再宣告的插件
```

## 行為說明

| Hook | 執行的 Krew 指令 | 說明 |
| --- | --- | --- |
| `PackageInstalled` | 無 | 直接讀 `$KREW_ROOT/receipts/NAME.yaml`。receipt 存在且 `status.source.name` 等於宣告的 index（空值視為 `default`）才算已安裝，版本取 receipt 的 `spec.version` |
| `PackageInstall` | `kubectl-krew update` 一次，再逐一 `kubectl-krew install --no-update-index -- SPEC` | 只安裝本批次的插件；一個失敗不會中斷其他插件，最後整批回報失敗 |
| `PackageUpgrade` | `kubectl-krew update` 一次，再逐一 `kubectl-krew upgrade --no-update-index -- NAME` | 只處理本批次的插件。index 列出的版本與 receipt 相同時直接略過 |
| `PackageUninstall` | `kubectl-krew uninstall -- NAME` | 只移除 mise 交付、且 receipt 仍來自同一個 index 的插件 |

- **一個插件只有一種寫法**：預設 index 不加前綴，`default/NAME` 會被拒絕並提示改寫成 `NAME`。這樣在 `NAME` 與 `default/NAME` 之間改寫設定時，`prune` 不會把仍在宣告中的插件當成已移除。
- **同名插件只能來自一個 index**：Krew 以插件名稱存放 receipt，同一個名稱只能安裝一份。同一批同時宣告 `krew:foo` 與 `krew:company/foo` 時視為設定錯誤並停止，不會依宣告順序決定結果。
- **已從其他 index 安裝**：Krew 遇到已安裝的名稱會略過並回傳成功，不會換 index。因此宣告的 index 與 receipt 不同時，狀態顯示為 `missing`，`apply` 會失敗並提示先 `kubectl krew uninstall NAME`，不會動到既有插件。以 `--manifest` 安裝的插件（receipt 記為 `detached`）同理。
- **不支援版本鎖定**：Krew 只會安裝 index 目前列出的版本，無法指定舊版。宣告成 `"krew:foo" = "1.2.3"` 時，mise 會顯示警告並略過該項目。
- **index 更新**：Krew 的 `install`、`upgrade` 原本就會先更新所有 index。為了每批只更新一次，hook 先執行一次 `kubectl-krew update`，再以 `--no-update-index` 處理各插件。更新失敗時整批停止，不會安裝任何插件。這一步只更新 index（插件清單），不會升級任何插件。
- **升級**：Krew 對已是最新版的插件執行具名 `upgrade` 時會回傳錯誤，因此 hook 先比對本機 index 的版本，相同就略過。若 index 列出的版本比已安裝的舊，Krew 會拒絕降版，hook 視為已是最新。
- **`KREW_ROOT`**：與 Krew 相同，優先使用 `KREW_ROOT`，未設定時用 `$HOME/.krew`；hook 執行 Krew 時會明確傳入同一個路徑。`KREW_ROOT` 必須是絕對路徑：Krew 本身會以當下目錄把相對路徑轉成絕對路徑，但 hook 的指令在家目錄執行、讀檔則以 mise 的工作目錄為準，相對路徑會讓兩者指向不同位置，因此直接回報錯誤，而不是猜測目錄。
- **唯讀與 dry-run**：`status` 與 `--dry-run` 只讀 receipt，不執行 `kubectl-krew`，也不會建立 `KREW_ROOT`（任何 `kubectl krew` 指令都會先建立目錄並可能搬移 index 結構）。
- **失敗診斷**：名稱格式錯誤、index 尚未加入、index 內找不到插件、index 不符與 Krew 本身的錯誤訊息，都會連同套件名稱列在整批的錯誤中。名稱格式錯誤的項目在 `status` 顯示為 `missing`，不影響其他項目的狀態。
- **`detached` 不能當 index 名稱**：Krew 把以 `--manifest` 安裝的插件記為 `detached`，`kubectl krew upgrade` 也會略過這類 receipt，因此 `detached/NAME` 會被拒絕；請替自訂 index 取其他名稱。
- Krew 預設 index 的插件未經安全審核，請只宣告你信任的插件。

## 開發與測試

```sh
mise plugins link krew .
mise bootstrap packages status
bash tests/run.sh
```

`tests/run.sh` 會建立獨立的 mise 目錄、`HOME` 與 `KREW_ROOT`，並在 `PATH` 放上假的 `kubectl-krew`（`tests/fake-kubectl-krew`）。假指令沿用 Krew 真實的目錄結構（receipt 與 index manifest），並記錄每次呼叫的參數與 `KREW_ROOT`，不會動到真實的 Krew。測試需要 `python3`。

`tests/smoke-real-krew.sh` 使用 `PATH` 上真實的 `kubectl-krew` 並連網，在空的臨時 `KREW_ROOT`、`HOME` 與 mise 目錄中實際安裝 `resource-capacity`，驗證 status、dry-run、apply、重跑、upgrade 與 prune，不會動到 `~/.krew`。需要 `git`。

GitHub Actions 會在 macOS 與 Linux 上，分別以 README 列出的最低測試版本與最新版 mise 執行同一份測試，另以 Krew v0.5.0 執行真實 Krew 的 smoke test，並每週排程執行一次。

## 授權

[MIT](LICENSE)
