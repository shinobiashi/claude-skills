# claude-skills

共有スキルの元本。`skills/<name>/` を編集し、`bash install.sh <name>` で `~/.claude/skills/` へ配置する（配置先は直接編集しない）。`bash install.sh --check` で配置先との差分を確かめる。

## 品質チェック（CI は無い）
- 変更したスキルの `scripts/test-*.sh`（偽の `gh` やスタブのツールで動くシナリオテスト。ネットワーク不要）
- `shellcheck -x skills/<name>/scripts/*.sh`。dev-cycle・wc-am-internal-license などは変更前から指摘が残っているので、旧版（`git archive`）と今の版の `shellcheck -f gcc` の出力を、行番号を除いて並べ替えて比べ、増えていないことを確かめる
- Python は `python3 -c 'import ast; ast.parse(open("x.py").read())'` で構文だけ確かめる（`py_compile` は `__pycache__` を残す）。Python のスクリプトのテストは `/usr/bin/python3`（3.9）でも流す（PATH の `python3` は 3.14 で、例えば `Path.is_file` が `PermissionError` を出さないので、古い版向けの `except` を通らない。PR #34）
- テストを足したら、修正前のスクリプトで落ちることも確かめる。テストの多くは対象スクリプトのパスを引数に取る（`bash test-x.sh <旧版のパス>`）。旧版はスキルのディレクトリごと取り出す（`git archive <commit> skills/<name> | tar -x -C <一時ディレクトリ>`）。`git show` で 1 ファイルだけ書き出すと実行ビットが落ち、`generate.py` が読む `../templates` のような隣のディレクトリも無いので、旧版が落ちても、テストが捕まえたのか環境の欠けなのか見分けられない
- 旧版に新しいテストを当てるときは、場面ごとにフィクスチャを元に戻す（`git checkout -q -- <file>`）。旧版はファイルを壊したまま次の場面へ進むので、戻さないと後の場面が偶然通り、どの件が捕まえたかを読み違える。偽のコマンドは `PATH` の先頭に置き、場所を確かめたいディレクトリは偽の `mktemp` で固定する（macOS の `mktemp -d` は `TMPDIR` を見ないので、`TMPDIR` で調べた確認は空振りしていた。PR #28）
- ミューテーション検証（review-loop の `mutate-check.sh`）は `--failure-line '^  FAIL - '` を付ける（`test-*.sh` は失敗を `  FAIL - <名前>` で出す）。何個もまとめて試す `mutate-batch.py` では、JSON のトップに `"failure_line": "^  FAIL - "` を書けば全件に効く
- review-loop 自身のスクリプト（`mutate-check.sh`・`mutate-batch.py`）に変異を当てるときは、2 本を scratchpad に写してそこから動かす（作業ツリーの版で動かすと、変異した自分自身で走る）。レビューの修正の後は、変異の一覧を最終の HEAD で流し直す（修正で書き換わった行の OLD は古くなる。PR #34 の B7 は R1 の修正の後、一度も流していなかった）。流し直すと、後から足したテストも同じ変異を捕まえて、`only: true` の件が NOT CAUGHT CLEANLY になることがある。そのときは `expect` に両方のテスト名を `|` でつなぐ（PR #36 の B8）。ゲート（Codex・Copilot）の修正の後も同じ（PR #41 では、3 コミット前の数で最終報告を書き、後から補足のコメントを足した）
- review-loop の独立サブエージェントが PR の worktree でテストを流している間に自分で変異を当てるときは、`git worktree add --detach` の別の worktree で行う（同じ作業ツリーだと、変異したファイルをサブエージェントのテストが読む）。サブエージェントに RESTORE FAILED や強制終了（`kill -KILL $PPID`）を再現させるときは、偽の `mktemp` で作業ディレクトリを scratchpad に固定するよう指示する（PR #32 では `$TMPDIR` に控えが 3 つ、PR #36 の R1 でも 2 つ残り、サブエージェントは消せなかった）
- trap・シグナルを扱うスクリプトのテストは、PATH の bash（Homebrew 5.x）で流す。`/bin/bash` 3.2 は trap の中で届いたシグナルの trap を後回しにするので、bash 5 でだけ起きる不具合をテストが捕まえない（PR #30 の 2 回目の Ctrl-C）。3.2 でも通ることは別に確かめる。どちらの bash も、前面で待っている子が終わるまで trap を走らせないので、すぐ止めたいなら子を `&` で起動して `wait` で待つか、子にもシグナルを送る（PR #39）
- `test-*.sh` の判定は、出力を here-string で渡す（`grep -q -- "$1" <<<"$OUT"`）。`set -o pipefail` の下の `echo "$OUT" | grep -q` は、grep が最初の一致でパイプを閉じると書き手が SIGPIPE で死に、一致を不一致と読む（bash 5.3 で 2000 回に 2 回。PR #38）。偽の `sleep` は `SECONDS` を進めないので、時計だけで終わる待ちは実時間で空回りし、回数を数える確認が機械の速さで変わる。数えるなら `--timeout` を待ちの間隔の倍数にする
- Edit の置き換えで、新しい文字列の末尾の空白が落ちることがある（PR #30 で `--only` の桁と `sed '…'` の空白が消えた）。コミットの前に、`git diff <base> -w --stat` と `git diff <base> --stat` が同じこと（空白だけの変更が無いこと）を確かめる
- ツールの引数（Write の内容、Bash のヒアドキュメント）に書いた `\uXXXX` は、その文字に変わって書かれることがある（PR #41 で、PR 本文の `\u0026` が `&` に、コミットメッセージの `\u002d\u002d` が `--` になった）。Python で `chr(92)` を使って組み立て、書いた後に `grep` で確かめる
- WordPress に依存する PHP（`wp eval-file` で動かすもの）は `php -l` で済ませず、偽の `$wpdb` と WP / WP-CLI のスタブで実際に動かすテストを書く（見本: `wc-studio-prod-copy/scripts/test-anonymize.sh`・`test-inventory.sh`。PR #5 では洗い出しの追加分が 1 ラウンドの間、一度も実行されていなかった）
- ブラウザーで動くもの（録音用ページ、`javascript_tool` に貼るスニペット）は、Playwright（`~/Dev/Japanized-for-WooCommerce/node_modules/playwright`）の Chromium で動かす。マイクは `--use-fake-device-for-media-stream`、管理画面は `~/Studio/*/wp-content/plugins/woocommerce/` の実際のテンプレートのマークアップで作り、REST は `page.route` の偽物にする。スクリプトは scratchpad に置く（PR #16・#18）。偽の REST は、応答の形を WordPress のソースで確かめて合わせる（`_links` の関係は `wp:` の CURIE に縮み、`_fields` で頼んだときだけ出る）。PR #41 の R1-5 は、偽物が完全な URI を返していたのでテストが通り、実際のサイトでは全投稿を飛ばす版が 1 ラウンド残った

## PR とレビュー
- コミットは `<type>(<skill>): ...`（例: `fix(dev-cycle): ...`）。変更は `CHANGELOG.md` の `[Unreleased]` に、新しいスキルは `README.md` の一覧にも足す
- `docs/` は無い。dev-cycle・review-loop の記録（`R*.md`・`G*.md`）は既定の `.git/dev-cycle/<ブランチ>/` に置き（コミットしない）、要約を PR 本文とラウンドのコメントに書く
- CI が無いので、dev-cycle の CI 待ち（`--wait-ci`・`--ci-only`）は使わない（`CI=none` で止まる）
- マージしたスキルは、post-merge で `bash install.sh <name>` を実行して配置する（レビュー中は配置しない）。`install.sh` は自分のディレクトリの `skills/` を配置するので、`main` の作業ツリーが別の PR のブランチにいるときは、マージした内容と同じツリーの worktree の `install.sh` を使う
- Codex は push では自動レビューしない（`request-gate-review.sh --request-codex`）。Copilot は PR を作った時点で依頼済みになる（PR #2）。そのため G1 は `--codex-only --request-codex` と `--wait-only --copilot-only` を並べて待つ（Copilot に二重に依頼しない。PR #32）。bot の指摘を保留するときは、理由に書くスクリプトの振る舞いを書く前に実測する（PR #36 の G2-1 で「控えはバイト列しか持たない」と返信したが、`cp` は mode も写すので訂正した）
- Copilot の本文だけの総評（具体的な欠陥の無い「🔵 Needs a closer look」。例: 実際の `gh` の失敗は未確認）は、依頼のたびに言い直される。保留にした内容の言い直しは既出として数え、収束にしてよい（PR #17・#38）
- `main` の作業ツリーには、別のスキルの未コミットの作業が残っていることが多い。PR のブランチの作業は一時ディレクトリの worktree で行い、`main` には触れない。worktree は `git worktree add --no-track -b <ブランチ> <パス> origin/main` で作る（`--no-track` が無いと upstream が `origin/main` になり、素の `git push` が `main` へ向かう。PR #30）。`main` を pull するときは、取り込むコミットと重なるファイル（たいてい `CHANGELOG.md`）だけを `git stash push -- <path>` で退けて戻し、下の方法で両側の行が残ったかを確かめる（ほかのファイルは IDE や別のセッションが開いていることがある）。scratchpad の worktree はセッションが変わると消える（commit とブランチは残り、失うのは未コミットの変更だけ。跡は `git worktree prune`。PR #23）
- `main` の未コミットの作業そのものを worktree へ複製して PR にしたときは、`main` に残るのはレビュー前のコピーなので stash して戻さない（戻すと pull した版とぶつかるか、レビュー前の版に戻る）。マージ後の pull の前に、コピーがブランチの最初のコミットと同じこと（`git hash-object <path>` と `git rev-parse <commit>:<path>`）を確かめてから捨てる
- `CHANGELOG.md` は並行する作業どうしで衝突しやすい（どちらも `[Unreleased]` の先頭に足す）。両側のエントリーを残し、両側の行がすべて残ったかを確かめる（`git show :2:CHANGELOG.md` と `:3:` の行のうち、結果に無いもの〔`command grep -vxF -f CHANGELOG.md`〕が 0 件。Claude Code の Bash の `grep` は ugrep の関数で、空行を「無い」と数える）。PR のブランチへは `main` をマージで取り込む（リベースするとレビューのスレッドが指すコミットが変わり、force push も要る）。並行する PR は 1 本マージされるたびに残りへ取り込み直す（PR #9 は先に取り込んだが、#7 のマージで同じ位置がまた衝突した）
