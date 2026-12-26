---
name: docker-cleanup
description: リポジトリごとに、Docker に残った不要なもの（wp-env のテスト側のデータ、同じ設定ファイルにできた 2 つ目の環境、worktree や一時コピーから起動した環境、使い捨てのテスト用 DB のコンテナとボリューム、使われていないイメージ）を棚卸しし、承認されたものだけを名前を指定して消すスキル。まずリポジトリ単位で片付け、その後マシン全体を見て、由来の分からないものを「これは何？」と証拠付きで示し、答えを台帳に残す。棚卸しと分類はスクリプト（inventory.py。読むだけで、何も消さない）。「Docker を片付けて」「Docker の容量を減らして」「使っていないコンテナやボリュームを消して」「テスト用の DB が残っている」「wp-env の古い環境を消して」「このボリュームは何？」「Docker.raw が大きい」「docker system df が大きい」「大きな作業が終わったので Docker を掃除して」などと言われたら使う。post-merge・dev-cycle の最終報告からも案内される。ポートの割り当ては dev-env、wp-env の構築・作り直しは wc-wp-env。
compatibility: "Docker Desktop 4.103.0（Docker Engine 29.10.2・Compose 5.8.1・containerd のイメージストア）、macOS 27.2 で確認（2026-12-26）。wp-env の環境名の決まりは、@wordpress/env 10.4.0・10.39.0・11.4.0・11.10.0・11.11.0・11.15.0・11.17.0・12.2.0 のソースを読んで確認。Python 3.9 以上（標準ライブラリのみ）。"
---

# /docker-cleanup — リポジトリごとに Docker の残りを片付ける

## 大前提

- **消すのは、名前を指定したものだけ**。承認を取り、削除の直前に `recheck` を通ったものだけを、1 つずつ名前で消す。
  コンテナと一緒に消える匿名ボリューム（`docker rm -v`）も、名前を承認の一覧に並べ、削除の直前に確かめ直す（「消す手順」の 2）。
- **次のコマンドは使わない**: `docker volume prune`・`docker image prune`・`docker system prune`・`docker builder prune`、
  `docker volume rm -f`・`docker rmi -f`・`docker rm -f`、`docker stop`・`docker kill`、`npx wp-env destroy`。
  prune は対象を名前で選べない。コンテナが無いことは、捨ててよいことを意味しない（wp-env の名前付きボリュームは、
  コンテナを消した後も残り、次の `wp-env start` がつなぎ直す）。`destroy` を使わない理由は `wc-wp-env` の
  `references/troubleshooting.md` §4。
- **動いているものには触らない**。動いている（一時停止中も）コンテナ、それがつないでいるボリューム、動いているコンテナが
  1 つでもあるプロジェクトのコンテナ・ボリューム・wp-env のイメージとディレクトリ、コンテナが使っているイメージ（停止中の
  コンテナでも）、台帳で `keep` のものは、スクリプトが `keep` にする。
  止めて消すことはしない。全部が `keep` なら、消すものは無いと報告して終わる（止めることを提案しない）。
  - イメージをプロジェクトに結び付けるのは、wp-env の名前（`<環境名>-wordpress` など）だけ。ほかのイメージは、コンテナが
    使っている間だけ `keep`。どのコンテナも使っていなければ、動いているプロジェクトがビルドしたものでも、タグの付いた
    ものは `unknown`（まとめて承認には入らない。「これは何？」で 1 件ずつ尋ねる）、タグの無いものは `disposable` に出る。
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
python3 "$I" all                        # マシン全体。keep は件数だけ（--show-keep で行も出す）
python3 "$I" all --root <dir>           # リポジトリを探す場所（既定は ~/Dev。ほかにもあれば --root を並べる）
python3 "$I" peek <volume>...           # ボリュームの最上位を見る（MySQL のデータなら DB の名前）
python3 "$I" recheck <kind>:<name>...   # 削除の直前。exit 0 = 全部まだ消してよい
python3 "$I" record <kind> <name> keep|disposable --note '<それが何か>'
```

- 読むだけで、何も消さない。`peek` は、ボリュームを読み取り専用でつないだコンテナを 1 つ動かし、終わると消す
  （ネットワーク無し。イメージは取得せず、手元の `busybox:latest` か `alpine:latest` を使う。無ければ `--image` で渡す）。
  この 2 つのイメージは、どのコンテナも使っていなくても `keep` に入る（両方消すと、`--image` を渡すまで `peek` が動かない）。
- Docker が応答しない、台帳が読めない・届かない（ディレクトリに入れない、リンクの先が無い）、wp-env のホームを一覧できない
  ときは exit 2 で止まり、一覧は出ない（空の一覧を「何も無い」と、届かない台帳を「記録が無い」と読まないため）。
- ボリュームの中を見るときは `peek` を使い、手で `docker run -v` を組まない。無い名前を渡すと Docker がその名前の
  ボリュームを作る。zsh では、`"$name:/v/$i:ro"` のように変数のすぐ後ろに `:ro` を書くと、`:r` が修飾子として読まれて
  `myvol:/v/0o` になり、`:ro` が付かずに読み書きでつながる（`"$name:/v:ro"` の形では起きない）。

`repo`・`all` の出力は、`# project` の表（環境の名前・状態・由来・note）と、タブ区切りの行（層・種類・名前・サイズ・持ち主・理由）。
`recheck`・`peek`・削除に渡すのは「名前」の列。`wpenv-dir` の行では、名前（`~/.wp-env/` の下のディレクトリ名）と持ち主
（Compose のプロジェクト名）の綴りが違うことがある（Compose は大文字を小文字にし、`.` などを落とす）。台帳の `project` には
持ち主の列を書く（プロジェクト名にならない綴りは `record` が断り、書く名前を示す）。wp-env のホームは `~/.wp-env`。
`WP_ENV_HOME` を設定している環境では、スクリプトはそこを見るので、下の `ls` と `rm` の行もその場所に読み替える。
ラベルの無いボリューム（匿名ボリュームを含む）は、つないでいるコンテナのどれかがそのディレクトリのものなら `repo` に出る。
その行の持ち主の列は、Docker が最初に返したコンテナのプロジェクトなので、別のプロジェクトの名前のことがある（握っているコンテナは理由の列に出る）。

| 層 | 入るもの | 扱い |
|---|---|---|
| `disposable` | 作った道具が作り直すもので、今は何も使っていないもの: wp-env のテスト側のボリューム（`mysql-test`・`tests-user-home`）のうちどのコンテナにもつながっていないもの、wp-env がビルドしたイメージとタグの無いイメージのうちどのコンテナも使っていないもの。台帳で `disposable` のもの | 一覧を見せ、まとめて承認を取る |
| `ask` | 由来の分かるプロジェクトのデータ（開発側の DB、`user-home`）、停止中のコンテナとそれがつないでいるボリューム（テスト側も。コンテナを消すまで空かない）、`~/.wp-env/<名前>` のディレクトリ | 環境ごとに、何が消えるかを添えて尋ねる |
| `unknown` | 由来が分からないもの（`all` だけ） | 下の「これは何？」 |
| `keep` | 上の「動いているものには触らない」に当たるもの | 触らない |

種類は `container`・`volume`・`image`・`wpenv-dir`。`wpenv-dir` は `~/.wp-env/` の下のディレクトリで、wp-env が取得した
WordPress とプラグインのほかに、サイトにアップロードしたファイル（`wp-content/uploads`）と `wp-content/debug.log` も入る。
取り直せるのは前者だけ。

サイズは、ボリュームは中身、イメージはそのイメージだけが持つ層（ほかと共有する層は消しても空かない）、`wpenv-dir` は
ファイルの大きさの合計。コンテナには無い（`-`）。`wpenv-dir` は、`repo`・`all` が一覧に出す行だけを測り、理由の末尾に
`uploads: <件数> files, <大きさ>` か `no uploads` を足す（`all` は `--show-keep` を付けなければ `keep` の層を測らない。
`recheck` は測らない）。読めないディレクトリやファイルがあると、理由に `could not read <N> of its directories or files` と
出る（その分はサイズに入っていないので、空だと読まない）。数が多いと時間がかかる（この Mac の 24 個・計 16.9GB で約 13 秒）。

uploads の件数だけでは、手で入れたものがあるかは決まらない。少ないときは中を見る。

```bash
ls "$HOME/.wp-env/<名前>"/*/wp-content/uploads
```

`wc-logs/`・`woocommerce_uploads/` と、直下の `woocommerce-placeholder*` は WooCommerce のもの（ログ、置き場を守るファイル、
プレースホルダー画像）。`<年>/<月>/` はメディアとして入れたもの。それ以外のフォルダーはプラグインの置き場で、取り直せない
ファイルがありうる（この Mac の、uploads が 14〜40 件の 6 個を見た結果。1 個には `<年>/<月>/` の画像が 7 件、別の 1 個には
決済プラグインの置き場に `.crt` があった）。

wp-env の環境は Docker Compose のプロジェクトで、名前は設定ファイルのパスから決まる（2 つの形は `dev-env` の SKILL.md）。
だから、同じリポジトリでも worktree や一時コピーから起動すると別の環境になり、ディレクトリを消すと持ち主が分からなくなる。

1 つの設定ファイルに、md5 そのものの名前の環境と `wp-env-<ディレクトリ名>-<md5 の先頭 8 桁>` の環境の 2 つがあることもある
（`# project` の表の note に `2 environments for one config file`）。**名前の形は、どちらが古いかを表さない**（2026-12-26 の
試運転では、md5 の名前のほうが後まで使われていた。コンテナの作成が 12/15 で、`wp-env-…` のほうは 11/27 から止まっていた）。
wp-env のコマンドがどちらを使うかは、同じ note に出る。

| note | 意味 |
|---|---|
| `wp-env uses this one (its directory is in the wp-env home)` | `~/.wp-env/<md5>` がある。wp-env はこの md5 の名前の環境を使う |
| `wp-env does not use this one while <md5> has a directory in the wp-env home` | もう一方。リポジトリで流す wp-env のコマンドは、この環境には届かない |
| `no directory of the md5 name in the wp-env home: wp-env 11.10 and later uses the name that starts with wp-env-, 11.4 and earlier the md5 name` | `~/.wp-env/<md5>` が無い。どちらを使うかは、そのリポジトリの wp-env の版で決まる |

md5 のほうのディレクトリ（`~/.wp-env/<md5>`）を消すと、11.10 以降の wp-env は次の `wp-env start` から `wp-env-…` の名前を
使う。その環境が残っていれば、そこにある DB と uploads につながる。wp-env が使っているほうを消すときは、もう一方をどうするかも
一緒に決める。

ここまでは `lib/config/load-config.js` を読んで確かめたもので、片方を消してから `wp-env start` を流して確かめてはいない。
読んだ版は compatibility の 8 つ（11.5〜11.9 と 12.2.0 より後は読んでいない）。そのリポジトリの版は
`node_modules/@wordpress/env/package.json` の `version`。

## 手順 A: リポジトリ単位（大きな作業の区切りに）

1. **範囲を決めて棚卸しする**。先に、消す前の大きさを控える（消した後では「前」が取れない）。

   ```bash
   docker system df
   du -h ~/Library/Containers/com.docker.docker/Data/vms/0/data/Docker.raw
   ```

   リポジトリのルートで `repo` を流し、`# project` の表を見せる。
   - `repo` は、渡したディレクトリの 3 階層下までの `.wp-env.json` から環境の名前を出し（`node_modules`・`vendor`・`.git`・
     `tmp`・`build`・`dist` の下は見ない）、コンテナや `~/.wp-env/<名前>/docker-compose.yml` がそのディレクトリの中を
     指している環境も拾う。
   - リポジトリの外の作業ツリー（`git worktree list`）や一時コピーから環境を起動していたら、そのパスも並べて渡す
     （もう消していてもよい）。新しいセッションはこの作業で何を使ったかを知らないので、ユーザーに尋ねる。パスが分からない
     ものは、手順 B で `the source is no longer on disk` として出る。
   - `# nothing in Docker belongs to these directories` なら、手順 2 と 5 だけ行って終わる。
   - 全部が `keep` のとき（動いている環境しか無いリポジトリでは、それが普通の結果）も、手順 2 と 5 だけ行う。
     3・4 は飛ばす。
   - 末尾の `# not shown: …` の行と、持ち主の無い未接続のボリュームが 1 つ以上あるときに出る
     `# for the machine-wide pass: …` の行は、マシン全体（手順 B）の分。件数を報告の「リポジトリの外」に書くだけにする。
     手順 2 で、このリポジトリが wp-env・Compose の外で DB を起動する（`docker run`）と分かったときだけ、ここで `all` と
     `peek` に進み、持ち主の無い匿名ボリュームを見る。
2. **リポジトリの知識と突き合わせる**。CLAUDE.md、`.claude/`（rules・skills・commands）、メモリ、`bin/`、`composer.json` と
   `package.json` の scripts から、テスト用の DB やコンテナの作り方を読む。書かれていないものは尋ねる（推測で `disposable` に
   しない）。メモリは、このセッションで使えるもの（会話に出ているメモリの一覧、メモリのツール）のうち、Docker・wp-env・
   テスト用の DB に触れたもの。使えるものが無ければ、無かったと報告に書いて進む。

   ```bash
   command grep -rnE 'docker (run|rm|stop|compose (down|rm))|wp-env (start|stop|clean|destroy)' . --include='*.sh' --include='composer.json' --include='package.json' --include='Makefile' --exclude-dir=node_modules --exclude-dir=vendor --exclude-dir=.git
   ```

   - `docker run` に `--rm` が無く、後始末が `-v` の無い `docker rm` だと、コンテナを消すたびに匿名ボリューム
     （MySQL のデータ）が 1 つ残る。`docker rm -v`（`docker rm -f -v`）か `docker run --rm` に直すことを提案する。
   - スクリプトが名前を付けて起動するコンテナ（`--name`）は、`repo` が `container <名前> named in <ファイル>:<行>` と示す。
   - そのスクリプトが作る DB の名前（`wordpress_test` など）と、名前を付けたコンテナが使い捨てであることを、ユーザーに
     確かめてから台帳に残す（下の「台帳」）。手順 B の `peek` が、その DB だけを持つ匿名ボリュームを見分けられるようになる。
3. **表を見せて承認を取る**。`disposable` はまとめて、`ask` は環境ごとに。`ask` には、消すと何が無くなるか
   （開発用の DB の中身、手で入れた設定やテストデータ、アップロードしたファイル）と、次の証拠を添える。止めてあるだけの
   環境は、残すのが既定。
   - 行の理由（`exited since <日付>`、`holds <ボリューム>`）と、`wpenv-dir` の行のサイズと uploads
   - `peek <ボリューム>` の結果（DB の名前と、いちばん新しい更新日 `newest=`）
   - 環境が 2 つあるときは、上の note。wp-env が使わないほうは、消すことを提案してよい（層は `ask` のまま。届かない
     ことだけを理由にせず、開発用の DB と uploads の量、最後に動いた日を添えて尋ねる）
   - 「残す」と答えられたら、「今回は消さない」のか「これからも尋ねなくてよい」のかを確かめる。後者のときだけ台帳に
     `project <持ち主> keep` を残す（そのプロジェクトは、テスト側のデータも含めて `keep` になり、尋ねられなくなる）
4. **消す**（下の「消す手順」）。
5. **報告する**（下の「報告」）。環境が動いていれば、リポジトリのルートで版を取って添える。開発側のサイトの版で、
   環境が 2 つあるときは wp-env が使うほうのもの。止まっていたら、起動せずに「未確認（停止中）」と書く。

   ```bash
   npx wp-env run cli wp core version
   npx wp-env run cli wp plugin get woocommerce --field=version
   ```

## 手順 B: マシン全体（リポジトリ単位が一巡した後に）

1. 手順 A の 1 と同じく消す前の大きさを控えてから、`all` を流す。`# project` の表には、動いていない環境がすべて出る。
   リポジトリを `~/Dev` 以外にも置いているなら `--root` を並べる（並べないと、そこの環境のうち、コンテナも
   `docker-compose.yml` も残っていないもの〔ボリュームだけのもの〕は、設定ファイルのパスと照らせず `unknown` になる）。
2. `disposable` は手順 A と同じ。`ask`（由来の分かるもの）は、そのリポジトリのセッションで扱うのが原則なので、
   ここでは一覧と合計を見せ、ここで消すかどうかを尋ねる。
3. **`unknown` は「これは何？」**。持ち主（プロジェクト）ごとにまとめ、証拠を添えて尋ねる。項目が多いときは、番号を
   振って 1 つのメッセージにまとめてよい（答えは番号ごとに受ける）。
   - `# project` の表の source と note。`the source is no longer on disk` は、ソースを消した worktree や一時コピーの環境
   - 行の理由（作成日、停止した日、サイズ）
   - ボリュームは `peek` の結果（DB の名前、最上位のファイル、いちばん新しい更新日）
   - `wpenv-dir` は、行のサイズと uploads。中の `docker-compose.yml` が指すパスは、表の source に
     `(docker-compose.yml in the wp-env home)` と出る。このファイルが無いディレクトリもあり（この Mac では 24 個中 5 個）、
     そのときの手がかりは、名前に入っているディレクトリ名と更新日だけ
   - イメージは、行の理由（作成日、同じイメージの別のタグ）と、その名前をビルド・取得しているスクリプト。心当たりの
     リポジトリの中で `git grep -n -- '<イメージ名>'` で探す（`~/Dev` 全体への `grep -r` は、`node_modules` を除いても
     この Mac では 5 分で終わらなかった。再起動の直後に 1 回測った）

   自分の見立てを書くときは、見立てであることを明示する。答えは「残す」「捨ててよい」「調べる」のどれかで受け、
   前の 2 つは台帳に残す。「調べる」は、何を調べれば分かるかを示して、今回は触らない。
4. 捨ててよいと答えたものを、下の手順で消す。

## 消す手順

1. 承認された名前を `<kind>:<name>` の一覧にする。止まっている環境を丸ごと消すときは、承認を取る時点で、その環境の
   コンテナ・ボリューム・イメージ・ディレクトリをすべて名前で並べる。承認が及ぶのは、そこに並べた名前だけ。
   コンテナを消すときは、`docker rm -v` が一緒に消す匿名ボリュームも名前で並べる（理由に `docker rm -v takes it along` の
   あるボリュームの行のうち、そのコンテナの行の `holds …` に先頭 12 桁が出ているもの）。
2. **直前に `recheck` を流す**（一覧を作ってから承認までの間に、別のセッションが環境を起動していることがある）。

   ```bash
   I=~/.claude/skills/docker-cleanup/scripts/inventory.py
   python3 "$I" recheck volume:<名前> image:<名前:タグ> container:<名前> wpenv-dir:<名前>; echo "EXIT=$?"
   ```

   消してよいのは `ok` で始まる行の名前だけ。`REFUSED` の行は外して、理由を報告に書く。exit 2 のときは何も消さない。
   停止中のコンテナが使っているイメージは、そのコンテナがある間は `REFUSED`（`used by <N> container(s)`）になる。

   コンテナを消すときは、その匿名ボリュームも `volume:<名前>` で同じ `recheck` に渡し、続けて `peek` を当て直す。
   `recheck` はボリュームの中を見ない: 承認の後に、中のデータベースが `keep` と記録されても `ok` のままで、それを出すのは `peek` だけ。

   ```bash
   python3 "$I" peek <匿名ボリュームの名前>...
   ```

   匿名ボリュームが `REFUSED` になったか、`peek` の最後の列が承認を取ったときと違えば（`holds a database recorded keep` が
   出た、など）、そのコンテナを消さずに外して尋ねる。
3. **名前を指定して消す**。順番はコンテナ、ボリューム、イメージ、ディレクトリ。

   ```bash
   docker rm -v -- <コンテナ名>        # 停止中のコンテナ。-v で、そのコンテナの匿名ボリュームも消える（名前付きは残る）
   docker volume rm -- <ボリューム名>
   docker rmi -- <イメージ名:タグ>      # タグの無いイメージは sha256:… の ID
   rm -r -- "$HOME/.wp-env/<ディレクトリ名>"
   ```

   - ディレクトリを消す行は、`recheck` が `ok` にした `wpenv-dir` の名前を、1 つずつ文字どおりに書く。名前を変数に入れて
     回さない（変数が空だと、行は `~/.wp-env` の全体を指す。この Mac では 24 個・16.9GB で、アップロードしたファイルを含む）
   - `docker rm -v` は、そのコンテナの匿名ボリュームを一緒に消す。台帳で `disposable` のコンテナでも、承認を取る前に、その
     匿名ボリューム（ボリュームの行の理由に `docker rm -v takes it along`）へ `peek` を当てる。
     `holds a database recorded keep`・`not recorded: …`・`not judged`・`only the first 300 of …`（最上位が多くて
     読み切れていない）のどれかが出たら、消さずに尋ねる。削除の直前には、手順 2 のとおり `recheck` と `peek` を当て直す
   - コンテナが握っているボリューム（理由が `attached to stopped container …`）は、先にそのコンテナを消す
   - **止まっている環境を丸ごと消すときは 2 回に分ける**。1 回目はコンテナと、その匿名ボリュームを、手順 2 のとおり
     `recheck` と `peek` で確かめてから、コンテナを `docker rm -v` で消す。
     その後に `repo`（マシン全体なら `all`）を流し直し、残りのボリューム・イメージ・ディレクトリを `recheck` し直してから消す
     （`repo` に出なくなった名前も、`recheck` には名前で渡せる。下の手順 4）
     （コンテナが無くなると、テスト側のボリュームと wp-env のイメージは `disposable` になり、開発側のボリュームは
     `ask`〔由来の分からない環境では `unknown`〕のまま残る）。
     2 回目に消してよいのは、手順 1 の承認の一覧に名前があり、2 回目の `recheck` が `ok` にしたものだけ
   - 断られたら（`volume is in use`、`must be forced`）、`-f` を付けずに止まり、対象から外す
   - `docker rmi` は、同じイメージに別のタグがあると、コンテナがそのタグの名前で作られていてもタグを外す。
     イメージは、`recheck` が `ok` にしたものだけを消す
   - 環境を丸ごと消した後は、空のネットワーク（wp-env は `<プロジェクト名>_default`）が残ることがある。ネットワークは
     スクリプトの一覧にも `recheck` の対象にも無く、ほかのプロジェクトが使っていないかを確かめられないので、
     このスキルでは消さない。その名前を、報告の「ネットワーク」の行に書く
   - ソースがあり、wp-env がその名前を引く環境を丸ごと作り直すなら、`wc-wp-env` の「環境を作り直すとき」に従う。
     wp-env が使わないほうの環境やソースの無い環境には wp-env のコマンドが届かないので、上の順で消す
4. **確かめる**。同じ `repo`・`all` を流し直して前の出力と見比べ、無くなった行が、消した名前と、`docker rm -v` が
   一緒に消した匿名ボリュームだけであることを見る。
   `repo` では、消したコンテナを手がかりに出ていた行も出なくなる（wp-env 以外のプロジェクトのボリュームと、ラベルの無い
   名前付きボリューム。そのディレクトリのものだと示していたのが、そのコンテナだった。偽の docker で、コンテナ 1 つを消す
   前後の `repo` を比べた）。消していない名前が `repo` から無くなったら、`all` に出ていることを見る（台帳に記録が無く、
   由来の手がかりも無い分は `unknown`）。
   `keep` の件数は、コンテナを消すと、それが使っていたイメージが `keep` から出る分だけ減る（止まっている環境の
   コンテナ 2 つを消すと、`keep` のイメージが 3 から 1 になった。偽の docker での確認）。それで説明できない減り方を
   していたら、止まって報告する。

棚卸しから承認までの間に Docker Desktop が終了・再起動していたら（`inventory.py` が exit 2 になった、コンテナの状態が
一斉に変わった）、一覧を作り直して承認を取り直す。起動し直した後、動いていた環境が一覧でどう出るかは確かめていない
（停止中として出るなら、停止した日が今日の環境は、使っていない証拠にならない）。

## 台帳

答えを残して、同じことを 2 度尋ねないためのファイル。`~/.config/docker-cleanup/known.json`（このマシンのもの。
環境の名前はこのマシンのパスから決まるので、リポジトリには置かない）。書くのは `record` で、手では編集しない。
台帳の行が読めずに止まったとき（`entry <番号>: …`）だけは、その行をファイルの中で直すか消す（`record` も先に台帳を読むので、
`record` では直せない）。
`record` は、台帳の隣の `known.json.lock`（空のファイル。消さなくてよい）をロックしてから台帳を読み、書き終えるまで持つ。
複数の `record` を同時に流しても、互いを待って、全部が台帳に入る。
台帳をシンボリックリンクで指しているときは、リンクの先のファイルを書き換える（リンクは残る）。ロックのファイルも、
リンクの先のファイルの隣にできる。

```bash
I=~/.claude/skills/docker-cleanup/scripts/inventory.py
python3 "$I" record project www-example keep --note '顧客のサイトの開発環境。DB は本番の複製'
python3 "$I" record container example-phpunit-db disposable --note 'example-plugin の bin/test-local.sh が起動する PHPUnit 用 MySQL'
python3 "$I" record database wordpress_test disposable --note 'PHPUnit のテスト DB'
```

| kind | name | 効き方 |
|---|---|---|
| `project` | Compose のプロジェクト名（持ち主の列） | `keep`: そのプロジェクトのコンテナ・ボリューム・wp-env のイメージとディレクトリが `keep`。`disposable`: 動いていなければ、それらが `disposable`（停止中のコンテナが使うイメージは、コンテナを消すまで `keep`。コンテナがつなぐ名前付きボリュームのうち、そのプロジェクトのラベルが無いものは `ask` のまま） |
| `container` | コンテナ名 | `disposable`: 停止中ならコンテナと、その匿名ボリュームが `disposable`（名前付きボリュームは `ask` のまま） |
| `volume` | 名前付きボリューム | そのボリューム |
| `image` | イメージ名。`mysql` なら全部のタグ、`mysql:8.4` ならそのタグだけ | そのイメージ |
| `database` | MySQL の DB 名 | `peek` の判定だけに効く（`every database is recorded disposable` など） |

- `keep` と `disposable` が重なれば `keep` が勝つ。動いているものは、`disposable` と記録されていても `keep`。
- note は 1 行で書く（改行やタブは `record` が断る。note は一覧の行にそのまま出る）。
- 匿名ボリュームの ID は記録できない（作り直すたびに変わる）。中身の DB 名か、それを作るコンテナ・プロジェクトを記録する。
  中身が DB でなく、作ったコンテナも残っていない匿名ボリュームは、記録する方法が無い（その回の答えだけで扱う）。
- `wpenv-dir` だけが残っている環境の答えは、`project <持ち主の列の名前>` で記録する。
- 匿名ボリュームを「捨ててよい」と答えられても、その DB 名を `disposable` と記録してよいかは別に尋ねる（記録すると、
  同じ名前の DB だけを持つボリュームが、これからは尋ねられずにまとめて承認の一覧に入る）。
- 記録するのは、ユーザーが答えたことだけ。自分の見立ては記録しない。答えを変えるのは、ユーザーがそう言ったときだけで、
  `--replace` を付ける。
- `peek` が `every database is recorded disposable` と出した匿名ボリュームは、`disposable` と同じに扱ってよい
  （一覧を見せて承認を取る）。匿名ボリュームの `not recorded: <名前>` は「これは何？」で尋ねる。
- `peek` は最上位の先頭 300 個までを読む。それより多いボリューム（binlog が溜まった MySQL のデータなど）には、判定の
  後ろに `only the first 300 of <N> entries were read` と出る（見えている DB が全部 `disposable` と記録済みでも、判定は
  `not judged` になる）。読めていない分に DB があるかもしれないので、`disposable` と同じには扱わず、尋ねる。
- プロジェクトのボリューム（`<プロジェクト名>_mysql` など）に `peek` を当てても `not recorded: wordpress` などと出るが、
  これは DB 名を記録する合図ではない。`wordpress`・`tests-wordpress` は wp-env の環境に共通の名前なので（この Mac の
  `~/.wp-env/*/docker-compose.yml` 19 個すべてがこの 2 つ）、`database` として記録しない（記録すると、開発用の DB を持つ
  匿名ボリュームまで `every database is recorded disposable` になる）。
  そのボリュームのことは、プロジェクトとして尋ねる。

## 報告

```markdown
## Docker の片付け: <リポジトリ名 または マシン全体>
- 見つかった環境: <名前> <状態>（由来。2 つあるときは、wp-env が使うほう）
- 消したもの: <種類ごとの件数とサイズ、名前の一覧>
- 残したもの: <ask・unknown で残したものと、その理由>
- 外したもの: <recheck が REFUSED にした、または Docker が断ったものと、その理由>
- 回収した量: docker system df <前> → <後> / Docker.raw <前> → <後>
- ビルドキャッシュ: <docker system df の Build Cache の行>（このスキルでは消さない）
- ネットワーク: <丸ごと消した環境の <プロジェクト名>_default。残っていることがある>（このスキルでは消さない。丸ごと消したとき）
- リポジトリの外: <repo の末尾の行の件数。手順 B の分>（リポジトリ単位のとき）
- 読んだもの: <CLAUDE.md・.claude/・メモリのうち、Docker に触れていたもの。無ければ「無し」>
- 台帳に残した答え: <kind name verdict>
- 提案: <スクリプトの直し（docker rm -v など）>
- 版: WordPress <版> / WooCommerce <版>（開発側のサイト。止まっていたら「未確認（停止中）」）
```

- 回収した量は、手順 1 で控えた `docker system df` と `Docker.raw` の割り当て（Docker Desktop）との差で書く。
  `wpenv-dir` を消した分は Docker の外なので、行のサイズで書く。macOS の空き容量は、すぐには
  増えないことがある（2026-12-26 の片付けでは、`Docker.raw` の割り当ては 114.2GB から 76.3GB に減ったが、空き容量は
  増えなかった。原因は確かめていない）。
- ビルドキャッシュは扱わない。大きさ（`docker system df` の `Build Cache` の行）を報告に書くだけにする。消す手段は
  全プロジェクトのキャッシュを対象にする `docker builder prune` しか無いので、このスキルでは実行せず、判断をユーザーに渡す。
