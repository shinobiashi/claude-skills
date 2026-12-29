---
name: jetpack-boost-css-check
description: Jetpack Boost をローカルで有効にせずに、本番で Boost が出す CSS の並びを確かめるスキル。ローカルにある無効な Boost プラグインのクラス（CSS の連結 Concatenate_CSS と、Critical CSS による非同期読み込み asynchronize_stylesheets）に WordPress のページを WP-CLI で通して描画し（render.php。終了時の shutdown までの DB への書き込みをトランザクションで巻き戻す）、`<link rel=stylesheet>` と `<style>` を文書の順に、`<noscript>` の中か・非同期か・連結されたかの印つきで並べ、「B は A より後」「この id は無い」「この CSS は非同期にならない」などを判定して終了コードで返す（head-report.py）。本番の DB の複製で Jetpack を有効にすると「サイトの重複（Identity Crisis）」が起きるので有効にできない、というときに使う。「本番でだけ CSS の効き方が違う」「Boost の連結で CSS の順番が変わる」「グローバルスタイルより前に出てしまう」「Critical CSS でテーマの CSS が後から効いてページが動く」「この CSS が Boost の連結から外れているか確かめて」「Boost を有効にせずに確かめて」「インラインにした CSS が Boost の後でも正しい位置に出るか」などと言われたら使う。
---

# jetpack-boost-css-check — Boost を有効にせずに、本番の CSS の並びを確かめる

Jetpack Boost の「CSS の連結」と「Critical CSS」は、本番でだけ `<head>` の CSS の並びと読み込み方を変える。
- **連結**: 連結した CSS をスタイルシートの最初に出す。そのため、グローバルスタイル（`global-styles-inline-css`）より前に出て、同じ詳細度のルールに負ける。
- **Critical CSS**: `<link>` を `media="not all"` の非同期にする。そのため、届いた時点で効き方が変わり、ページが動く。

ローカルは Boost を有効にしないので、この差に気づけない。本番の DB の複製で Jetpack を有効にすると、本番の Jetpack 接続に「サイトの重複（Identity Crisis）」の判定が出るおそれがあり、有効にできない。

このスキルは、ローカルにある**無効な** Boost のクラスを直接読み込んでページを描画し、本番と同じ処理を通した HTML を作って、CSS の並びを確かめる。

| ファイル | 役割 |
|---|---|
| `scripts/run.sh` | 入口。WP-CLI の `eval` で `render.php` を実行し、描画した HTML を取り出して `head-report.py` に渡す。exit 0 判定がすべて合格 / 1 不合格がある / 2 描画できなかった（Boost が無い・有効・https のサイトを WP-CLI の `--url` 無しで動かした・リダイレクト・`exit`・致命的なエラー・`START TRANSACTION` か `ROLLBACK` の失敗・ページの後の WP-CLI の失敗・WP-CLI の出力を読む awk や sed の失敗。`exit`・致命的なエラーでは、PHP のエラーと出力の最後を表示する）か、ページに CSS が 1 つも無い。ページが 200 以外を返したときは警告して続ける。CSS が 1 つも無くても、判定が 1 つ以上あり、そのすべてが `--absent` なら、警告を出して判定する（合格なら exit 0） |
| `scripts/render.php` | WordPress の中で動く。`$wp_styles` を Boost の `Concatenate_CSS` に差し替え、`Display_Critical_CSS::asynchronize_stylesheets()` を `style_loader_tag` に、`display_critical_css()` を `wp_head` に（優先度は `Display_Critical_CSS::HEAD_PRIORITY` があればそれ、無ければ Boost 4.7 と同じ 0）掛けてから、指定したページを `template-loader.php` で描画する。Boost を読み込んでからプロセスの終わりまでの DB への書き込みを 1 つのトランザクションにまとめ、WordPress の `shutdown` アクションが終わった後に巻き戻す（`START TRANSACTION` が失敗したら、`shutdown` アクションも外して何も書かずに、Boost を読み込まずに止め、`ROLLBACK` が失敗したらエラーにする）。Boost は連結のパスを `jb_transient_concat_paths_*` の option に書き、Boost の Jetpack autoloader は `shutdown` アクションで、無効な Boost を含むプラグインのパスを `jetpack_autoloader_plugin_paths` の transient に書く（巻き戻せないものは「再現しないもの」） |
| `scripts/head-report.py` | HTML の `<link rel=stylesheet>` と `<style>` を文書の順に並べる。各行には、場所（head/body）・`<noscript>` の中か・`async`（Boost の非同期）・`concat`（`/_jb_static/` か `/boost-cache/static/`）の印を付ける。指定した判定の結果を `PASS`/`FAIL` で出す |
| `scripts/test-head-report.sh`・`scripts/test-run.sh` | シナリオテスト（偽の WP-CLI と HTML の雛形で動く。WordPress もネットワークも不要） |
| `scripts/test-render.sh` | `render.php` を実際に動かすシナリオテスト。`run.sh` が作るコードを偽の WP-CLI が php で実行する。偽の `$wpdb` が SQL を順に記録し、WordPress のフック・`shutdown` アクション・テンプレートと Boost はスタブ（php が無いと `SKIPPED` を出して exit 77。合格ではない） |

必要なもの:
- ローカルの WordPress（Studio・wp-env など）に、Boost が**無効のまま**インストールされていること。
- WP-CLI と Python 3。

確かめた環境:
- Boost 4.7.0・WordPress 7.1.5・Studio（SQLite）。
- Boost 4.10.3・WordPress 7.2・WP-CLI 3.0.1・MySQL 8.0（使い捨ての Docker。`docker exec` 越しの WP-CLI）。同じサイトで Boost を有効にして HTTP で取った HTML と比べ、http の 2 ページと https の 1 ページで `head-report.py` の一覧が同じだった。巻き戻し（描画の前後で DB の行が同じ）・404 と 503 の `status:`・リダイレクト・https で `--url` が無いときの停止も確かめた。
- 確かめていないもの: `npx wp-env run` 越しの実行、Cloud CSS、プラグインの多いサイトでの MySQL。

## 手順

### 1. 本番の設定と版を写す

- **何が有効か**: 本番の Boost で有効なのは、「CSS の連結」と「Critical CSS」（または Cloud CSS）のどちらか、あるいは両方か。無効なものは `--no-concat`・`--no-critical` で外す。
- **連結しない CSS**: 本番の「CSS の連結から除外する」リストを `--css-excludes` に渡す（Boost の設定画面で見る）。渡さなければ Boost の既定（`admin-bar`・`dashicons`・`elementor-app`）になる。
- **版**: ローカルの Boost の版（`run.sh` が `boost_version:` で出す）と本番の版を比べる。違うときは、該当するクラスの差を GitHub の配布用リポジトリで確かめる。差が判定に関わらない部分だけなら、そのまま使える（例: 4.7.0 と 4.9.0 の差は、連結した `<link>` を出す `print_style_tag()` だけで、連結しないハンドルの経路は同じだった）。
  ```bash
  for v in 4.7.0 4.9.0; do
    gh api "repos/Automattic/jetpack-boost-production/contents/app/lib/minify/class-concatenate-css.php?ref=$v" --jq .content | base64 --decode > "/tmp/concat-$v.php"
  done
  diff /tmp/concat-4.7.0.php /tmp/concat-4.9.0.php
  ```

### 2. 描画して判定する

```bash
S=~/.claude/skills/jetpack-boost-css-check/scripts/run.sh

# Studio（WP-CLI はサイトのディレクトリで動かす）
bash "$S" --wp "studio wp" --cwd ~/Studio/<site> --path / \
  --after global-styles-inline-css:anchor-base-theme-inline-css \
  --absent anchor-base-theme-css \
  --not-async anchor-base-theme-inline-css \
  --async 'all-css-*'

# https のサイト（WP-CLI の --url で、WordPress を最初から HTTPS で読み込ませる）
bash "$S" --wp "studio wp --url=https://<site>.local/" --cwd ~/Studio/<site> --path / --present 'all-css-*'

# wp-env（wp-env run 越しは未検証。確かめたのは Studio と docker exec 越しの WP-CLI）
bash "$S" --wp "npx wp-env run cli wp" --cwd <project> --path /shop/ --present 'all-css-*'
```

- **https のサイト**（`home` が `https://`）は、`--wp` に WP-CLI の `--url=<home の URL>` を付ける。付けないと exit 2 で止まる（Boost を読み込まず、描画もしない。このスクリプトは DB に何も書かないが、`START TRANSACTION` の前に止まるので、ほかのプラグインが `shutdown` アクションで書き込む分は、普通の WP-CLI のコマンドと同じく残る）。
  - WP-CLI は `--url` が無いと HTTPS 無しで WordPress を読み込み、URL を http で作る。Boost の連結はスキームまで `site_url()` と同じ URL だけを取るので、`/` で始まる相対 src の CSS（`/wp-includes/` のコア CSS など。プラグインが同じ形で登録したものも）が連結から外れ、本番と違う並びになる。相対 src は Boost が `home_url()` で絶対 URL にし、これは `home` に従って https になるが、`site_url()`・`content_url()` は `is_ssl()` に従って http のままになるため。`content_url()` などで作った URL の CSS は、比べる相手と同じ http なので連結に残る。
  - 描画の途中で `$_SERVER['HTTPS']` を立てても直らない。読み込みの間に作った URL は http のまま残り、ほかの CSS まで連結から外れた（Studio で確認）。

- **`--path`**: サイトのルートからのパス。クエリも付けられる（`/?p=22`）。同じサイト（ホストとポートが同じ）の URL も渡せ、パスとクエリだけを使う。別のサイトの URL は exit 2 で断る。
  - リダイレクトするページ（空のカートのチェックアウトなど）は exit 2 になり、行き先と、その行き先を描画するための `--path` を表示する。表示された `--path` で描画し直す。WP-CLI 3 は `wp_redirect()` をすべて止める（行き先が消え、戻り値も `false` になる）ので、`render.php` がそのフィルターを外している。
  - `exit`・`die`・致命的なエラーで止まったページも exit 2 になり、PHP のエラー（最初の 1 行）と出力の最後の数行を表示する。
  - 200 以外（404・403・503 など）は警告を出して描画を続ける。`status:` には、ページが最後に設定したステータスを出す。下書きの投稿は 404 になる。
- **判定**（id はシェルのワイルドカード可。連結した CSS は `all-css-*` のように id が毎回変わる）:

  | 判定 | 意味 | `<noscript>` の中 |
  |---|---|---|
  | `--present ID` | ある | 数えない |
  | `--absent ID` | 無い | 数える |
  | `--after A:B` | どの A も、最初の B より前にある | 数えない |
  | `--async ID` | 一致する `<link>` が、すべて Boost の非同期になっている | 数えない |
  | `--not-async ID` | 非同期になっていない。`<noscript>` の写しも無い | 数える |

- `--save-html FILE` で、描画した HTML を残せる（Critical CSS の `<style>` や、連結した URL を見るとき）。

### 3. 読み方

- **出力の一覧は本番の `<head>` と同じ並び**。並びを決めるもの:
  - 連結に入った CSS は、`concat` の 1 本にまとまって先頭近くに出る。
  - 連結に入らないものは、キューの順に出る。入らないのは、外部の URL、`src` の無いハンドル（`global-styles` やインラインにした CSS）、除外したハンドル、`css_do_concat` で外したもの。
- **Critical CSS がある本番では、`<link>` の多くが `async`（と `<noscript>` の写し）になる**。描画をブロックしたい CSS が `async` になっていたら、`jetpack_boost_async_style` フィルターが効いていない。
- **ダミーの Critical CSS**（`--critical-css`。既定 `body{margin:0}`）は、非同期化を起こすためだけのもの。中身は本番の Critical CSS と違う。最初の描画の見た目までは再現しない。
- **本番での確かめ**: 判定に通ったら、デプロイ後にキャッシュを通さない本番の HTML（`?nocache=<時刻>`）でも同じ並びかを見る。本番の Boost は、このスクリプトが扱わない処理も行うため（下の「再現しないもの」）。

## 再現しないもの

- **JS の連結と「JS の後回し」**（render-blocking-js の出力バッファーでの書き換え）・画像の CDN・ページキャッシュ: どれも通していない。
- **本物の Critical CSS の中身と、`load` での無効化**: 中身はダミーで、`load` での無効化はブラウザーの JS で行う。
- **`wp` アクションの優先度 10 の中の順番**: Boost は `plugins_loaded` で `wp`（優先度 10）にフックを登録するので、それより後（`init` など）に登録された優先度 10 の `wp` のコールバックは、本番では Boost の後に走る。`render.php` は WordPress の読み込みの後に登録するので、ここでは Boost の前に走る。そのコールバックが足す `style_loader_tag` のフィルター（優先度 10）は、本番では非同期化された後のタグを、ここでは前のタグを受け取る（Boost 4.10.3 で確認）。ほかの優先度と、`plugins_loaded` より前に登録されたものは、本番と同じ順番になる。
- **キャッシュのあるローカル**: 永続的なオブジェクトキャッシュ（Redis など）があると、巻き戻した option がキャッシュに残る（Boost が連結の URL を解くときに読むだけで、害は小さい）。Jetpack の autoloader の transient（`jetpack_autoloader_plugin_paths`）は DB に入らずキャッシュに残るので、巻き戻らない。次のリクエストで、他のプラグインの autoloader が無効な Boost のパッケージも読み込みの候補にすることがある（そのリクエストの終わりに書き直される）。
- **巻き戻せない書き込み**: MyISAM の表。MySQL では、DDL（`CREATE TABLE`・`ALTER TABLE` など。初めての表示で表を作るプラグイン）と `START TRANSACTION` が暗黙にコミットするので、それを実行するプラグインがあると（`COMMIT` も同じ）、それまでの書き込みも巻き戻らない。描画中に PHP の `register_shutdown_function()` で登録された処理は、巻き戻しの後に動くので、その書き込みも巻き戻らない。`shutdown` アクションの中で致命的なエラーが起きると、PHP は残りの shutdown 関数を飛ばすので `ROLLBACK` は送られない（コミットしないまま接続が切れるので DB が捨てる。`run.sh` は exit 2）。
- **ログイン状態**: WP-CLI からの描画なので、ログインしていない訪問者のページになる。

## 落とし穴

- **https のサイトは `--url` を付ける**: 上の「2. 描画して判定する」を参照。
- **Boost を有効にしない**（本番の DB の複製では特に）。`render.php` は、Boost が有効なときは描画せずに exit 2 を返す（有効なら、ページをそのまま見ればよい）。
- **`wp eval-file` ではなく `wp eval` に渡している**: Studio の WP-CLI は、サイトの外のファイル（スキルのディレクトリ）を読めないため。コードは `run.sh` が `render.php` から作る。設定は base64 の JSON で渡すので、引用符で壊れない。
- **プラグインが無効だと `jetpack_boost_ds_get()` が無い**: `render.php` が、除外リストだけを返す代わりの関数を定義する。
- **WP-CLI の警告**（`Undefined array key "SERVER_NAME"` など）: 描画の前に `$_SERVER` を設定して避けている。それでも出る警告は、HTML の外に出るので判定には入らない。

## 実例

anchor-base-ec PR #13（2026-11-26）: テーマの CSS を `<link>` から `<style>` に変えたときに使った。
- インラインの `<style>` が、連結した CSS・グローバルスタイル・英字フォントの `<link>`（非同期）の後に出ることを確かめた。
- `<link>` に戻る経路で、テーマの CSS が連結されず、非同期にもならないことを確かめた（`theme.min.css` に一時的に `</style>` を足して確かめた）。
- デプロイ後の本番の HTML も、同じ並びだった。

## 検証

```bash
D=~/Dev/claude-skills/skills/jetpack-boost-css-check/scripts
bash "$D/test-head-report.sh" "$D/head-report.py"
bash "$D/test-run.sh" "$D/run.sh"
bash "$D/test-render.sh" "$D/render.php" "$D/run.sh"   # php が要る（無いと SKIPPED で exit 77）
shellcheck -x "$D"/*.sh
php -l "$D/render.php"
```
