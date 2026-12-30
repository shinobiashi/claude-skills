# claude-skills

共有スキルの元本。`skills/<name>/` を編集し、`bash install.sh <name>` で `~/.claude/skills/` へ配置する（配置先は直接編集しない）。`bash install.sh --check` で配置先との差分を確かめる。

## 開発の進め方と、先に読むファイル
開発サイクル（計画 → 実装 → review-loop → PR → ゲート）は、専用スキル `skill-cycle` で回す。中身は `dev-cycle` との差分だけなので、`dev-cycle` と頼まれたときも `.claude/skills/skill-cycle/SKILL.md` を読んで当てる。

次の作業の前に、スキルを使わないときも、`.claude/skills/skill-cycle/references/` の該当するファイルを Read する。自動では読み込まれない（`.claude/rules/` は使わない。`main` で始めたセッションが worktree のファイルを読んでも、パス指定のルールは届かなかった。issue #100）。
- スクリプト・テスト・SKILL.md のコマンドを書く、直す、レビューする: `writing-scripts.md`
- 品質チェックを流す（`install.sh`・シェル・Python・`*.md` のコマンドを変えた、テストを足した、変異を当てる）: `quality-checks.md`
- レビューとゲートを回す、PR 本文・報告を書く: `review-and-gates.md`

学びの追記先（post-merge の手順 5）も同じ分け方にする。この `CLAUDE.md` に足すのは、どの作業でも要る決まりだけ。`skill-cycle` の手順が変わるときは、その SKILL.md を直す。

## 品質チェック（CI は無い）
- 全スイートは `bash test-all.sh --matrix` で流す（bash 5・Python 3.14 と、`/bin/bash` 3.2・`/usr/bin/python3` 3.9 の両方。スキル名を渡すとその分だけ）。名前を渡さない全スイートを流すのは、PR を作る直前と、最終報告の直前（PR の後にコミットを足したとき）の 2 回。その間の修正では、コミットの前に、変えたスキルの名前を渡して流す（`install.sh`・`test-all.sh` とそのテストを変えたときは全スイート。`shellcheck-diff.sh`・`placeholder-diff.py`・`suite-diff.sh` だけなら、そのテストだけ。PR #113 は 77 行の文面の変更で、状態ファイルに残る全スイートの実行が 6 回あった）。報告に書く件数は、最後に出る `commit:` の行が最終の HEAD で、未コミットの変更が無いことを確かめてから、その出力から取る。手でループを組んで数えない。`--all-checks` を付けると、`shellcheck-diff.sh`・`placeholder-diff.py`・`git diff --check`・Python の構文も続けて調べる。流し方と判定は `test-all.sh --help`。`test-all.sh` を変えたら `bash test-test-all.sh` を流す（`/bin/bash` でも）
- 変更したスキルの `scripts/test-*.sh`（偽の `gh` やスタブのツールで動くシナリオテスト。ネットワーク不要）
- Edit の置き換えで、新しい文字列の末尾の空白が落ちることがある（PR #30 で `--only` の桁と `sed '…'` の空白が消えた）。コミットの前に、`test-all.sh --all-checks` の出力に `NOTE: lines that differ in white space only:` の行が無いことを確かめる（`test-all.sh` を流さない変更では、`git diff <base> -w --stat` と `git diff <base> --stat` が同じこと）。ブロックを `if` の中へ移すなど、字下げを意図して変えたときは出る。そのときは、挙がったファイルが字下げを変えたファイルだけであることを確かめる（PR #57）
- ツールの引数（Write の内容、Bash のヒアドキュメント）に書いた `\uXXXX` は、その文字に変わって書かれることがある（PR #41 で、PR 本文の `\u0026` が `&` に、コミットメッセージの `\u002d\u002d` が `--` になった）。Python で `chr(92)` を使って組み立て、書いた後に `grep` で確かめる
- Claude Code の Bash ツールのシェルは zsh。引用符なしの `$X` は語に分かれず（`bash install.sh $NAMES` は並び全体を 1 つの名前として渡す）、`${PIPESTATUS[0]}` は空になる。名前の並びは文字どおりに書くか `bash -c '…'` の中で展開し、終了コードは `cmd > log 2>&1; echo "EXIT=$?"` で取る（PR #57）。`git show $REF:path` の `:s`・`:h` などは zsh の修飾子として読まれ、`bad substitution` で止まる。`"${REF}:path"` と書く（PR #84）

## PR とレビュー
- コミットは `<type>(<skill>): ...`（例: `fix(dev-cycle): ...`）。変更は `CHANGELOG.md` の `[Unreleased]` に、新しいスキルは `README.md` の一覧にも足す
- `CHANGELOG.md` に書くのは、マージされる版が何をするか（できないこと・確かめていない場面を含む）。テスト・変異の件数と、レビューのラウンドごとの経過（どの指摘で何を直したか）は書かず、PR 本文と最終報告に書く。レビューの修正で `CHANGELOG.md` を直すのは、書いた挙動が変わるときだけ（PR #114 では、ゲートの修正のたびに経過を足し、`CHANGELOG.md` だけのコミットが 5 本あった。PR #95 では、件数を直す前の PR 本文を読んだ Copilot が、`CHANGELOG.md` との件数の食い違いを 1 件指摘した）。前からあるエントリーは書き換えない
- `docs/` は無い。dev-cycle・review-loop の記録（`R*.md`・`G*.md`）は既定の `.git/dev-cycle/<ブランチ>/` に置き（コミットしない）、要約を PR 本文とラウンドのコメントに書く
- CI が無いので、dev-cycle の CI 待ち（`--wait-ci`・`--since` なしの `--ci-only`）は使わない（`CI=none` で止まる）。最後の push の後の `--ci-only --since` は別で、Copilot のレビューを待つために使う
- マージしたスキルは、post-merge で `bash install.sh <name>` を実行して配置する（レビュー中は配置しない）。名前はいくつでも渡せる（`skills/` に無い名前が 1 つでもあれば、何も配置せずに exit 1）。配置の後は `bash install.sh --check` で差が 0 件になったことを確かめる。`install.sh` は自分のディレクトリの `skills/` を配置するので、`main` の作業ツリーが別の PR のブランチにいるときは、マージした内容と同じツリーの worktree の `install.sh` を使う
- `main` の作業ツリーには、別のスキルの未コミットの作業が残っていることが多い。PR のブランチの作業は一時ディレクトリの worktree で行い、`main` には触れない。worktree は `git worktree add --no-track -b <ブランチ> <パス> origin/main` で作る（`--no-track` が無いと upstream が `origin/main` になり、素の `git push` が `main` へ向かう。PR #30）。`main` を pull するときは、取り込むコミットと重なるファイル（たいてい `CHANGELOG.md`）だけを `git stash push -- <path>` で退けて戻し、下の方法で両側の行が残ったかを確かめる（ほかのファイルは IDE や別のセッションが開いていることがある）。scratchpad の worktree はセッションが変わると消えることがある（commit とブランチは残り、失うのは未コミットの変更だけ。跡は `git worktree prune`。PR #23）。残っていることもあり（PR #68 の分）、そのブランチは worktree を外すまで消せないので、後始末では `git worktree list` で前の PR の分も見る。PR のブランチが別の worktree にあるとき（同じブランチは 2 つの worktree に置けない）は、`git worktree add --detach <パス> origin/<ブランチ>` で作り、`bash ~/.claude/skills/dev-cycle/scripts/gate-round.sh push <ブランチ>` で push する（HEAD を早送りで送り、マージ済みの PR・既定のブランチ・リモートに無い名前は断る。PR #84・#106）
- `main` の未コミットの作業そのものを worktree へ複製して PR にしたときは、`main` に残るのはレビュー前のコピーなので stash して戻さない（戻すと pull した版とぶつかるか、レビュー前の版に戻る）。マージ後の pull の前に、コピーがブランチの最初のコミットと同じこと（`git hash-object <path>` と `git rev-parse <commit>:<path>`）を確かめてから捨てる
- `CHANGELOG.md` は並行する作業どうしで衝突しやすい（どちらも `[Unreleased]` の先頭に足す）。両側のエントリーを残し、両側の行がすべて残ったかを確かめる（`git show :2:CHANGELOG.md` と `:3:` の行のうち、結果に無いもの〔`command grep -vxF -f CHANGELOG.md`〕が 0 件。Claude Code の Bash の `grep` は ugrep の関数で、空行を「無い」と数える）。衝突の印は行単位で解消する（`re.S` を付けた正規表現の `.*` は改行にも当たり、後ろの 700 行余りを消した。両側の行の確認で気づいた。PR #119 の後始末）。PR のブランチへは `main` をマージで取り込む（リベースするとレビューのスレッドが指すコミットが変わり、force push も要る）。並行する PR は 1 本マージされるたびに残りへ取り込み直す（PR #9 は先に取り込んだが、#7 のマージで同じ位置がまた衝突した）
