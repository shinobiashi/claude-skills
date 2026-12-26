---
name: docker-cleanup
description: リポジトリごとに、Docker に残った不要なもの（wp-env のテスト側のデータ、同じ設定ファイルにできた 2 つ目の環境、worktree や一時コピーから起動した環境、使い捨てのテスト用 DB のコンテナとボリューム、使われていないイメージ）を棚卸しし、承認されたものだけを名前を指定して消すスキル。まずリポジトリ単位で片付け、その後マシン全体を見て、由来の分からないものを「これは何？」と証拠付きで示し、答えを台帳に残す。棚卸しと分類はスクリプト（inventory.py。読むだけで、何も消さない）。「Docker を片付けて」「Docker の容量を減らして」「使っていないコンテナやボリュームを消して」「テスト用の DB が残っている」「wp-env の古い環境を消して」「このボリュームは何？」「Docker.raw が大きい」「docker system df が大きい」「大きな作業が終わったので Docker を掃除して」などと言われたら使う。post-merge・dev-cycle の最終報告からも案内される。ポートの割り当ては dev-env、wp-env の構築・作り直しは wc-wp-env。
compatibility: "Docker Desktop（Docker Engine 29.10.2・Compose 5.8.1・containerd のイメージストア）、@wordpress/env 10.39 / 12.2、macOS 27.2 で確認（2026-12-26）。Python 3.9 以上（標準ライブラリのみ）。"
---

# /docker-cleanup — リポジトリごとに Docker の残りを片付ける

## 大前提

- **消すのは、名前を指定したものだけ**。承認を取り、削除の直前に `recheck` を通ったものだけを、1 つずつ名前で消す。
- **次のコマンドは使わない**: `docker volume prune`・`docker image prune`・`docker system prune`・`docker builder prune`、
  `docker volume rm -f`・`docker rmi -f`・`docker rm -f`、`docker stop`・`docker kill`、`npx wp-env destroy`。
  prune は対象を名前で選べない。コンテナが無いことは、捨ててよいことを意味しない（wp-env の名前付きボリュームは、
  コンテナを消した後も残り、次の `wp-env start` がつなぎ直す）。`destroy` を使わない理由は `wc-wp-env` の
  `references/troubleshooting.md` §4。
- **動いているものには触らない**。動いているコンテナ、それがつないでいるボリューム、動いているコンテナが 1 つでもある
  プロジェクトの全部、コンテナが使っているイメージ、台帳で `keep` のものは、スクリプトが `keep` にする。止めて消すことはしない。
- **順番は、リポジトリ単位が先、マシン全体が後**。何が使い捨てかを知っているのは、そのリポジトリの CLAUDE.md・メモリ・
  スクリプトを読めるセッション。全体では、由来の分からないものを推測で消さず、「これは何？」と尋ねて答えを台帳に残す。
- **WordPress・WooCommerce の更新は、このスキルでは行わない**（版を報告に添えるだけ）。片付けと同時に版を上げると、
  その後テストが落ちたときに原因を分けられない。
- **commit しない**。リポジトリのスクリプトの直し（下の手順 2）は提案までで、そのリポジトリの決まりに従う。

## スクリプト

```bash
I=~/.claude/skills/docker-cleanup/scripts/inventory.py
python3 "$I" repo                       # 今いるリポジトリ（git の作業ツリー）の分
python3 "$I" repo <dir>...              # ディレクトリを指定。消した後の worktree のパスでもよい
python3 "$I" all                        # マシン全体。keep は件数だけ（--show-keep で全部）
python3 "$I" peek <volume>...           # ボリュームの最上位を見る（MySQL のデータなら DB の名前）
python3 "$I" recheck <kind>:<name>...   # 削除の直前。exit 0 = 全部まだ消してよい
python3 "$I" record <kind> <name> keep|disposable --note '<それが何か>'
```

- 読むだけで、何も消さない。`peek` は、ボリュームを読み取り専用でつないだコンテナを 1 つ動かし、終わると消す
  （ネットワーク無し。イメージは取得せず、手元の `busybox:latest` か `alpine:latest` を使う。無ければ `--image` で渡す）。
  この 2 つのイメージは、どのコンテナも使っていなくても `keep` に入る（両方消すと、`--image` を渡すまで `peek` が動かない）。
- Docker が応答しない・台帳が読めないときは exit 2 で止まり、一覧は出ない（空の一覧を「何も無い」と読まないため）。
- ボリュームの中を見るときは `peek` を使い、手で `docker run -v` を組まない。無い名前を渡すと Docker がその名前の
  ボリュームを作る。zsh では `"$name:/v:ro"` の `:r` が修飾子として読まれ、`:ro` が付かずに読み書きでつながる。

`repo`・`all` の出力は、`# project` の表（環境の名前・状態・由来）と、タブ区切りの行（層・種類・名前・サイズ・持ち主・理由）。

| 層 | 入るもの | 扱い |
|---|---|---|
| `disposable` | 作った道具が作り直すもので、今は何も使っていないもの: wp-env のテスト側のボリューム（`mysql-test`・`tests-user-home`）、wp-env がビルドしたイメージ、タグの無いイメージ。台帳で `disposable` のもの | 一覧を見せ、まとめて承認を取る |
| `ask` | 由来の分かるプロジェクトのデータ（開発側の DB、`user-home`）、停止中のコンテナとそれがつないでいるボリューム、`~/.wp-env/<名前>` のディレクトリ | 環境ごとに、何が消えるかを添えて尋ねる |
| `unknown` | 由来が分からないもの（`all` だけ） | 下の「これは何？」 |
| `keep` | 上の「動いているものには触らない」に当たるもの | 触らない |

種類は `container`・`volume`・`image`・`wpenv-dir`（`~/.wp-env/` の下のディレクトリ。ダウンロードした WordPress とプラグインが入る）。
サイズは、ボリュームは中身、イメージはそのイメージだけが持つ層（ほかと共有する層は消しても空かない）。

wp-env の環境は Docker Compose のプロジェクトで、名前は設定ファイルのパスから決まる（2 つの形は `dev-env` の SKILL.md）。
だから、同じリポジトリでも worktree や一時コピーから起動すると別の環境になり、ディレクトリを消すと持ち主が分からなくなる。
`~/.wp-env/<設定ファイルのパスの md5>` が無いとき、新しい wp-env は `wp-env-<ディレクトリ名>-<md5 の先頭 8 桁>` を作るので
（@wordpress/env 12.2 の `lib/config/load-config.js`）、1 つの設定ファイルに 2 つの環境があることもある。`# project` の表の
note に `2 environments for one config file` と出る。

## 手順 A: リポジトリ単位（大きな作業の区切りに）

1. **範囲を決めて棚卸しする**。リポジトリのルートで `repo` を流す。この作業で worktree や一時コピーから環境を起動して
   いたら、そのパスも並べて渡す（もう消していてもよい）。`# project` の表を見せる。
   `# nothing in Docker belongs to these directories` なら、手順 2 だけ行って終わる。動いている環境しか無いリポジトリでは、
   全部が `keep` になる。それが普通の結果で、消すものは無い。
2. **リポジトリの知識と突き合わせる**。CLAUDE.md・メモリ・`bin/`・`composer.json` と `package.json` の scripts から、
   テスト用の DB やコンテナの作り方を読む。書かれていないものは尋ねる（推測で `disposable` にしない）。

   ```bash
   command grep -rnE 'docker (run|rm|stop|compose (down|rm))' . --include='*.sh' --include='composer.json' --include='package.json' --include='Makefile' --exclude-dir=node_modules --exclude-dir=vendor --exclude-dir=.git
   ```

   - `docker run` に `--rm` が無く、後始末が `-v` の無い `docker rm` だと、コンテナを消すたびに匿名ボリューム
     （MySQL のデータ）が 1 つ残る。`docker rm -v`（`docker rm -f -v`）か `docker run --rm` に直すことを提案する。
   - スクリプトが名前を付けて起動するコンテナ（`--name`）は、`repo` が `container <名前> named in <ファイル>:<行>` と示す。
   - そのスクリプトが作る DB の名前（`wordpress_test` など）と、名前を付けたコンテナが使い捨てであることを、ユーザーに
     確かめてから台帳に残す（下の「台帳」）。手順 B の `peek` が、その DB だけを持つ匿名ボリュームを見分けられるようになる。
3. **表を見せて承認を取る**。`disposable` はまとめて、`ask` は環境ごとに。`ask` には、消すと何が無くなるか
   （開発用の DB の中身、手で入れた設定やテストデータ）を添える。止めてあるだけの環境は、残すのが既定。
4. **消す**（下の「消す手順」）。
5. **報告する**（下の「報告」）。環境が動いていれば、版を添える。

   ```bash
   npx wp-env run cli wp core version
   npx wp-env run cli wp plugin get woocommerce --field=version
   ```

## 手順 B: マシン全体（リポジトリ単位が一巡した後に）

1. `all` を流す。`# project` の表には、動いていない環境がすべて出る。
2. `disposable` は手順 A と同じ。`ask`（由来の分かるもの）は、そのリポジトリのセッションで扱うのが原則なので、
   ここでは一覧と合計を見せ、ここで消すかどうかを尋ねる。
3. **`unknown` は「これは何？」**。持ち主（プロジェクト）ごとにまとめ、証拠を添えて 1 つずつ尋ねる。
   - `# project` の表の source と note。`the source is no longer on disk` は、ソースを消した worktree や一時コピーの環境
   - 行の理由（作成日、停止した日、サイズ）
   - ボリュームは `peek` の結果（DB の名前、最上位のファイル、いちばん新しい更新日）
   - `wpenv-dir` は `du -sh "$HOME/.wp-env/<名前>"` と、その中の `docker-compose.yml` が指すパス

   自分の見立てを書くときは、見立てであることを明示する。答えは「残す」「捨ててよい」「調べる」のどれかで受け、
   前の 2 つは台帳に残す。「調べる」は、何を調べれば分かるかを示して、今回は触らない。
4. 捨ててよいと答えたものを、下の手順で消す。

## 消す手順

1. 承認された名前を `<kind>:<name>` の一覧にする。
2. **直前に `recheck` を流す**（一覧を作ってから承認までの間に、別のセッションが環境を起動していることがある）。

   ```bash
   I=~/.claude/skills/docker-cleanup/scripts/inventory.py
   python3 "$I" recheck volume:<名前> image:<名前:タグ> container:<名前> wpenv-dir:<名前>; echo "EXIT=$?"
   ```

   消してよいのは `ok` で始まる行の名前だけ。`REFUSED` の行は外して、理由を報告に書く。exit 2 のときは何も消さない。
3. **名前を指定して消す**。順番はコンテナ、ボリューム、イメージ、ディレクトリ。

   ```bash
   docker rm -v -- <コンテナ名>        # 停止中のコンテナ。-v で、そのコンテナの匿名ボリュームも消える（名前付きは残る）
   docker volume rm -- <ボリューム名>
   docker rmi -- <イメージ名:タグ>      # タグの無いイメージは sha256:… の ID
   D="$HOME/.wp-env/<ディレクトリ名>"; [ -d "$D" ] && rm -r -- "$D"
   ```

   - コンテナが握っているボリューム（理由が `attached to stopped container …`）は、先にそのコンテナを消す
   - 断られたら（`volume is in use`、`must be forced`）、`-f` を付けずに止まり、対象から外す
   - `docker rmi` は、同じイメージに別のタグがあると、コンテナがそのタグの名前で作られていてもタグを外す。
     イメージは、`recheck` が `ok` にしたものだけを消す
   - 環境を丸ごと消した後は、空のネットワーク（wp-env は `<プロジェクト名>_default`）が残ることがある。消すなら
     `docker network rm -- <名前>`（コンテナがつながっていれば Docker が断る）
   - ソースがあり、wp-env がその名前を引く環境を丸ごと作り直すなら、`wc-wp-env` の「環境を作り直すとき」に従う。
     2 つ目の環境やソースの無い環境には wp-env のコマンドが届かないので、上の順で消す
4. **確かめる**。同じ `repo`・`all` を流し直し、消した名前が出ないこと、`keep` の件数が減っていないことを見る。

## 台帳

答えを残して、同じことを 2 度尋ねないためのファイル。`~/.config/docker-cleanup/known.json`（このマシンのもの。
環境の名前はこのマシンのパスから決まるので、リポジトリには置かない）。書くのは `record` で、手では編集しない。

```bash
I=~/.claude/skills/docker-cleanup/scripts/inventory.py
python3 "$I" record project www-example keep --note '顧客のサイトの開発環境。DB は本番の複製'
python3 "$I" record container example-phpunit-db disposable --note 'example-plugin の bin/test-local.sh が起動する PHPUnit 用 MySQL'
python3 "$I" record database wordpress_test disposable --note 'PHPUnit のテスト DB'
```

| kind | name | 効き方 |
|---|---|---|
| `project` | Compose のプロジェクト名 | `keep`: そのプロジェクトの全部が `keep`。`disposable`: 動いていなければ全部が `disposable` |
| `container` | コンテナ名 | `disposable`: 停止中ならコンテナと、その匿名ボリュームが `disposable`（名前付きボリュームは `ask` のまま） |
| `volume` | 名前付きボリューム | そのボリューム |
| `image` | イメージ名（タグ無し） | その名前のイメージ |
| `database` | MySQL の DB 名 | `peek` の判定だけに効く（`every database is recorded disposable` など） |

- `keep` と `disposable` が重なれば `keep` が勝つ。動いているものは、`disposable` と記録されていても `keep`。
- 匿名ボリュームの ID は記録できない（作り直すたびに変わる）。中身の DB 名か、それを作るコンテナ・プロジェクトを記録する。
- 記録するのは、ユーザーが答えたことだけ。自分の見立ては記録しない。答えを変えるのは、ユーザーがそう言ったときだけで、
  `--replace` を付ける。
- `peek` が `every database is recorded disposable` と出した匿名ボリュームは、`disposable` と同じに扱ってよい
  （一覧を見せて承認を取る）。`not recorded: <名前>` は「これは何？」で尋ねる。

## 報告

```markdown
## Docker の片付け: <リポジトリ名 または マシン全体>
- 見つかった環境: <名前> <状態>（由来）
- 消したもの: <種類ごとの件数とサイズ、名前の一覧>
- 残したもの: <ask・unknown で残したものと、その理由>
- 外したもの: <recheck が REFUSED にした、または Docker が断ったものと、その理由>
- 台帳に残した答え: <kind name verdict>
- 提案: <スクリプトの直し（docker rm -v など）>
- 版: WordPress <版> / WooCommerce <版>（環境が動いているとき）
```

- 回収した量は、`docker system df` の前後と、`Docker.raw` の割り当て（Docker Desktop。
  `du -h ~/Library/Containers/com.docker.docker/Data/vms/0/data/Docker.raw`）で書く。macOS の空き容量は、すぐには
  増えないことがある（2026-12-26 の片付けでは、`Docker.raw` の割り当ては 114.2GB から 76.3GB に減ったが、空き容量は
  増えなかった。原因は確かめていない）。
- ビルドキャッシュは扱わない。大きさ（`docker system df` の `Build Cache` の行）を報告に書くだけにする。消す手段は
  全プロジェクトのキャッシュを対象にする `docker builder prune` しか無いので、このスキルでは実行せず、判断をユーザーに渡す。
