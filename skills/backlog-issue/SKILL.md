---
name: backlog-issue
description: review-loop・dev-cycle が「今回は直さない指摘」を送った docs/review-backlog.md の行から GitHub issue を立て、行の「起票状況」を issue の番号に書き戻すスキル。未起票の行の一覧、重複する issue の検索、行の内容を今のコードで確かめ直すこと、リポジトリの書式に合わせた本文、backlog の重大度・起票状況の書き換え（表の読み書きはスクリプト backlog.py。同じ ID の行が何行あっても取り違えない）までを通す。「backlog を issue にして」「R1-X1 を起票して」「未起票の指摘を見せて」「バックログの残りを issue にしたい」「backlog の起票状況を書き換えて」などと言われたら使う。
---

# backlog-issue — review-backlog の行を GitHub issue にする

事実の確かめ直しと本文は Claude が行い、表の読み書きは `scripts/backlog.py` に任せる。表のセルを `sed` や書き捨ての Python で
書き換えない（`R1-X1` のような ID はブランチごとに何度も出て、`R1-X10` の一部でもあり、ほかの行の「内容」にも書かれる）。

```bash
S=~/.claude/skills/backlog-issue/scripts/backlog.py
python3 "$S" list --pending                       # 「未起票」で始まる行（行番号・追記日・ID・重大度・起票状況・内容の先頭）
python3 "$S" show 'R1-X1' --line 187              # 1 行の全列
python3 "$S" mark 'R1-X1' '#56（2026-12-15 起票）' --line 187 --severity Medium
```

## 引数

- **ID**（複数可）— 「ID」の列の文字列。無ければ `list --pending` の結果を見せ、どれを issue にするか尋ねる
- 記録を `docs/` に置かないリポジトリでは、backlog は
  `$(git rev-parse --path-format=absolute --git-common-dir)/dev-cycle/<ブランチ>/review-backlog.md`。`backlog.py` のどのコマンドにも `--file` で渡す。
  以下の `<backlog>` は、`docs/review-backlog.md` か、このファイルのパス

## 手順

### 1. 対象の行を決める

- `show <ID>` で全列を読む。同じ ID の行が複数あれば exit 2 で候補が出るので、`--line` で選ぶ。どれのことか会話から決まらなければ尋ねる
- `list --pending` の `NOTE: 未起票 later in the cell` は、済んだ行（`解消済み（未起票のまま）`）と、一部だけ残った行
  （`一部解消（JS は未起票）`）。後者は未起票の残りなので、`show` で読んで一覧に添える
- 起票状況がもう `#N` や「対応不要」の行は、そのまま起票しない。見せて確かめる
- 同じ原因の行は、1 つの issue にまとめてよい。まとめ方は手順 5 の確認で示す

### 2. リポジトリの書式を見る

```bash
gh repo view --json nameWithOwner,visibility,defaultBranchRef
gh issue list --state all --limit 5 --json number,title,body,labels,milestone
gh api "repos/{owner}/{repo}/milestones" --jq '.[].title'      # 開いている milestone（無ければ何も出ない）
```

題の形（`fix: …` など）・本文の見出し・言語・ラベルの付け方を、最近の issue に合わせる。

### 3. 重複を探す

```bash
gh issue list --state all --search '<関数名や症状の語>' --json number,state,title
```

語を変えて 2〜3 回探す。同じ内容の issue があれば新しく立てず、その番号を行に書き戻す（手順 7）案を出す。関連するだけの issue は、本文から参照する。

### 4. 事実を今のコードで確かめ直す

backlog の文をそのまま写さない。行番号・関数名・起きる条件・結果を、既定ブランチの最新のコードで確かめる。出どころの PR がまだ
開いていれば、PR をマージした結果でも確かめるかを決める（この手順の最後）。

- 既定ブランチでもう直っていれば起票せず、起票状況を「解消（…）」に直す案を出す。開いている PR が直しているだけなら「解消」と書かない
  （この手順の最後）
- 影響は、行に書かれた経路のほかでも起きないかを見る（payjp-for-wc #56 では、影響が大きいのは行に無い経路だった）
- 行番号には版を添える（既定ブランチの sha か「#55 のマージ後」）。マージ前の PR のブランチの行番号は、既定ブランチと違う
- 重大度は、確かめた結果で決め直す。行と違えば、手順 7 で行の重大度も同じ値にする
- 出どころの PR は、backlog の置き場所で引き方が違う。`docs/review-backlog.md` なら、行を足したコミットから引く（`git blame` は、
  後で起票状況を直したコミットを指すことがある）。ID が重複するときは、`-S` に「内容」の特徴のある一部を渡す。`$SHA` が空なら、
  行はまだコミットされていない（今のブランチの PR が出どころ）:

```bash
SHA=$(git log -S'| <ID の列の全体> |' --reverse --format=%H -- docs/review-backlog.md | head -n 1)
gh api "repos/{owner}/{repo}/commits/$SHA/pulls" --jq '.[] | "#\(.number) \(.state) merged_at=\(.merged_at // "-") \(.title)"'
```

  `.git/dev-cycle/<ブランチ>/` の backlog は git の履歴に無いので、パスのブランチ名から引く（同じ名前のブランチを使い回していれば
  複数出る。行の追記日と比べて選ぶ）:

```bash
gh pr list --state all --head '<ブランチ>' --json number,title,state,createdAt,mergedAt
```

**出どころの PR がまだ開いているとき**（上の出力で `open merged_at=-`、または `"state":"OPEN"`。dev-cycle の最終報告の後など）は、既定ブランチに
その PR の変更が入っていない。既定ブランチだけで確かめると、PR が持ち込むもの（マージの後にだけ起きる）を「起きない」と読み、PR が直すもの
（マージで消える）を起票する。事実が依るパス（読んだファイル・実行したファイル）ごとに、今の既定ブランチと、PR をマージした結果とで同じかを
先に見る。リポジトリのトップで、パスごとにブロックの全体を流す（`<…>` は、どれも単一引用符の中で置き換える。パスはトップからの相対。`M` は次の呼び出しに残らない）:

```bash
git fetch origin 'pull/<N>/head' && H=$(git rev-parse FETCH_HEAD) && git fetch origin &&
  echo "default=$(git rev-parse 'origin/<既定ブランチ>') head=$H" &&
  M=$(git merge-tree --write-tree 'origin/<既定ブランチ>' "$H") && echo "merged=$M" &&
  git rev-parse 'origin/<既定ブランチ>':'<path>' "${M:?}":'<path>'; echo "exit=$?"
```

`merged` は、既定ブランチに PR の head をマージした結果の tree（head が既定ブランチを含んでいれば、head と同じ中身）。`git merge-tree` のこの形は
git 2.38 以降にある。head そのものとは比べない: head が既定ブランチより遅れていると、既定ブランチが後から変えたパスまで、PR の変更に見える。

- `merged=` の行の後に同じ ID が 2 行出れば、そのパス（ディレクトリなら配下のすべて）はマージの前後で同じ。事実が依るパスがどれも同じなら、
  既定ブランチの版で 1 度確かめればよい。実行するファイルは、親のディレクトリで比べる（ファイルの ID は中身だけで、実行ビットの違いは出ない）
- ID が違うか、`fatal: path '<path>' does not exist in …`・`… exists on disk, but not in …` で止まれば（その版に無い。パスの打ち間違いでも出る）、
  両方の版で確かめる。読むなら `git show 'origin/<既定ブランチ>:<path>'` と `git show '<merged の ID>:<path>'`。実行するなら、版ごとに、その版の
  全体を新しいディレクトリへ取り出して流す（`<版>` は `origin/<既定ブランチ>` か merged の ID。2 つのパスは、作業ツリーの外の絶対パス）:

```bash
IDX='<まだ無いファイルのパス>'; GIT_INDEX_FILE="$IDX" git read-tree '<版>' &&
  GIT_INDEX_FILE="$IDX" git checkout-index -a --prefix='<新しい空のディレクトリ>'/; echo "exit=$?"
```

  作業ツリーと、リポジトリの index は変わらない（index は `IDX` のファイルに作る）。`git archive` では取り出さない: `.gitattributes` の
  `export-ignore` に当たるファイル（テストのディレクトリなど）を、何も言わずに落とす
- `merged=` の行が出ないときは、どこで止まったかを見る:
  - `default=` の行も無い → その前の `git fetch` が失敗している
  - `default=` の行の後が `exit=1` だけ → PR が既定ブランチと衝突している（並行する PR どうしの `CHANGELOG.md` など。
    `merge-tree: … - not something we can merge` も出ていれば、衝突ではなく、`origin/<既定ブランチ>` が手元に無い。名前の誤りなど）。
    `git merge-tree --write-tree --name-only --no-messages 'origin/<既定ブランチ>' '<head の sha>'` の 1 行目が tree の ID、2 行目からが衝突したパス。
    事実が依るパス（ディレクトリなら、その配下も）がそこに無ければ、1 行目の ID で比べる:
    `M='<1 行目の ID>'; git rev-parse 'origin/<既定ブランチ>':'<path>' "${M:?}":'<path>'`。
    あれば、そのパスのマージした結果は、PR が既定ブランチを取り込むまで決まらない（tree の中のそのファイルには、衝突の印が入っている）
  - `fatal: refusing to merge unrelated histories` → 履歴の浅いクローンで、共通の祖先が手元に無い。`git fetch --unshallow origin` の後に流し直す
- 結果を版ごとに分けて、起票するかを決める:
  - マージした結果でだけ起きる → 起票し、本文に「PR #N のマージ後に生じる」と書く。既定ブランチで起きないことを「もう直っている」と読まない
    （claude-skills #112: コードのコメントと SKILL.md の説明の食い違いは、PR #110 が SKILL.md を直して生じるもので、マージ前の `main` には無かった）
  - 既定ブランチでだけ起きる（PR が直している）→ 起票しない。起票状況は `未起票（PR #N のマージで解消する見込み）` のように「未起票」で始める
    （「解消（PR #N）」と書くと `list --pending` に出なくなり、PR がマージされなかったときに拾えない）
  - どちらでも起きる → 起票する。本文で「どちらの版でも同じ」と書くのは、両方の版の結果を見た行だけ（同じ #112 で、出力の中身を PR の head の分でしか
    見ていなかった 1 行を「両方で流し、結果は同じ」の表に入れ、作成後に `main` の出力も見て直した）
- コマンドは書いたとおりに使う:
  - `<…>` は、どれも単一引用符の中にある。値はそのまま入れ、値の中の `'` だけを `'\''` と書く（パスも、ブランチの名前も同じ）。
    二重引用符の中や引用符の外に書くと、値の `$`・バッククォート・`;` がシェルに読まれる（`$HOME` を含むパスは別のパスになり、`$(…)` を含むパスと、
    バッククォートや `;` を含むブランチの名前は、その中のコマンドが実行された。`'` を `'\''` と書かなかったときも同じ）
  - `:?` が無いと、`M` が空の呼び出しでは `:<path>` が index（今チェックアウトしている版）を指し、マージした結果と比べたことにならない
    （既定ブランチをチェックアウトしていると、PR が変えたパスにも同じ ID が 2 行出る）
  - `"$M:<path>"` とまとめて書かない。zsh は `$M:` の後ろの文字を修飾子として読むことがある（`$H:tool/same.txt` と書くと、git に
    `<sha>ool/same.txt` が渡って止まった）
- PR が `origin` でないリモートにあるとき（fork 運用の `upstream` など）は、`origin` をそのリモートの名前にする。PR の無いリモートや、違う番号では
  `fatal: couldn't find remote ref pull/<N>/head` で止まる
- 閉じられてマージされなかった PR（`"state":"CLOSED"`。`commits/$SHA/pulls` には出ない）の変更は既定ブランチに入らない。既定ブランチの版だけで確かめる

### 5. 本文を書き、確認を取る

本文はファイルに書く。必ず入れるもの:

- **出どころ** — PR の番号と backlog の ID（`docs/review-backlog.md` の `<ID>`。`.git/` の下の backlog はほかの人には見えないので、
  パスは書かず「PR #N の review backlog の `<ID>`」とする）
- **事実** — 起きる条件と結果。手順 4 で確かめたことだけを書き、実行して確かめたことと、読んで確かめたことを分ける。出どころの PR が
  開いたままなら、どの版で確かめたか（ブロックの `default=` と `head=` の sha）も書く
- **重大度** と理由
- **提案** — 直し方の案、足すテスト

ローカルの絶対パス・個人や顧客の情報は入れない（公開リポジトリでは特に）。公開リポジトリで、直っていない脆弱性の具体的な手口になる
内容なら、issue にせずに止まって相談する。

題・本文・ラベルを見せ、AskUserQuestion で「この内容で作る / 直す / やめる」を確かめる。milestone はリリースの範囲の判断なので自分では付けず、
開いている milestone があれば、同じ確認で付けるかどうかを尋ねる。

### 6. issue を作る

```bash
gh issue create --title '<題>' --body-file <本文ファイル> --label <ラベル>      # milestone を付けると決まったら --milestone '<題>' も
```

複数の issue が関係するときは、すべて作ってから、互いの番号を本文に足す（`gh issue edit <N> --body-file <ファイル>`）。

### 7. backlog に書き戻す

```bash
cp '<backlog>' <控えのファイル>
python3 "$S" mark '<ID>' '#56（2026-12-15 起票）' --line <行番号> --file '<backlog>'      # 重大度を変えたら --severity も
diff -u <控えのファイル> '<backlog>'
```

- 出力の「古い値 -> 新しい値」と `diff` で、狙った行だけが変わったことを確かめる（`git diff` は、`.git/` の下の backlog では何も出さず、
  前からの未コミットの変更も混ざる）
- 起票状況は丸ごと置き換わる。古い値に残すべき経緯（「PR #62 で保留。ユーザー判断」など）があれば、新しい値に含める
- 手順 4 で「内容」が誤りだと分かった行は、「内容」のセルを Edit で直す（スクリプトは起票状況と重大度だけを書く）

### 8. PR 本文を直す

backlog に送ったことを「今回は直さない指摘」などに書いた PR 本文があれば、issue の番号を足す。GitHub の今の本文から作る:

```bash
gh pr view <N> --json body --jq .body > <本文ファイル>      # これを直す
bash ~/.claude/skills/dev-cycle/scripts/gate-round.sh body <N> <本文ファイル>
```

### 9. 報告し、コミットは指示を待つ

issue の番号と URL、書き換えた行、起票しなかった行と理由を報告する。`docs/` の backlog の変更は、ユーザーの指示があってからコミット・push する
（ドキュメントだけの変更なので、既定ブランチへ直接でよいかはリポジトリの決まりに従う）。

## backlog.py の決まり

- 書き換えるのは、ID の列に**完全に一致する行がちょうど 1 件**のときだけ。0 件・2 件以上は候補を出して exit 2 で、ファイルに触れない。
  `--line` は候補を絞るだけで、その行の ID が違えば exit 2。行番号は、ファイルが変わったら `list` で取り直す
- 指定したセルのほかは、改行コード・末尾の改行・不正なバイトも含めて変えない
- 列は見出しの名前（`追記日`・`ID`・`重大度`・`場所`・`内容`・`起票状況`）で探す。`起票状況` の無い表では `list`・`show` だけが使える
- コードスパンの中の `|` は区切りと見なさない。**GitHub の表示とは違う**: GitHub はコードスパンの中でも `|` で列を分けるので、その行は
  画面では列がずれる（`\|` と書けばどちらでも正しく読める）
- 区切りがはっきりしない行は、`list` が NOTE で知らせ、`show`・`mark` は断る。列の足りない行、コードスパンの中の `|` の両側に空白がある行
  （`a | b`）、区切りの `|` の両側に空白が無い表でコードスパンの中に `|` がある行、
  両側に空白のある `|` とどちらの側にも空白の無い `|`（コードの外の `a|b`）が混ざる行、対のないバッククォートで区切りがコードの中に入って見える行。
  列数が偶然合っただけの読み方で、隣のセルを消さないため。手で `\|`・`` \` `` に直してから使う
- それでも、列の足りない行の「内容」に、コードの外の `|` が区切りと同じ空白の付き方で入っている（`a | b`・`a| b`、空白の無い表の `a|b`）と、
  正しい行と見分けられず、「内容」の後ろが書き換わる。`mark` の出す `古い値 -> 新しい値` の古い値が、本当に「起票状況」だったかを必ず見る
- 新しい値に改行・`|` は書けない（`|` は `\|` と書く）
- コードブロックや HTML コメントの中の表も、ふつうの表として読む
- 終了コードは 0（できた）と 2（引数の誤り、行が決まらない、安全に書けない）

Python 3.9 以降、標準ライブラリだけで動き、通信しない。テストは `bash scripts/test-backlog.sh`（`PYTHON=/usr/bin/python3` で別の版でも流す）。
