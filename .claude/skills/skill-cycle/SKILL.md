---
name: skill-cycle
description: >
  claude-skills リポジトリ（共有スキルの元本）専用の開発サイクル。`dev-cycle` を、このリポジトリの条件
  （CI と docs/ が無い、PR の作業は一時ディレクトリの worktree、Codex は依頼・Copilot は待つだけ、配置はマージの後）で
  回すための差分だけを書いたもの。このリポジトリで「issue #N を進めて」「skill-cycle」「dev-cycle」「スキルを直して PR まで」
  「ゲートラウンドを回して」「サイクルを再開して」と言われたら使う。
---

# /skill-cycle — claude-skills の開発サイクル

`dev-cycle` スキルの手順（Step 0〜8、承認と確認のゲート、「絶対にしないこと」、引数、報告の形）をそのまま使い、
下の差分だけを当てる。食い違うときはこのファイルと `CLAUDE.md` を優先する。`dev-cycle` の本文はここに写さない。
まだ読み込んでいなければ、先に `dev-cycle` を Skill ツールで起動する（引数はそのまま渡す）。

## いつ、どの参照ファイルを読むか

`references/` のファイルは自動では読み込まれない。文脈が圧縮されると読んだ内容も残らないので、その後は読み直す
（この SKILL.md も、圧縮の後は先頭の一部しか残らないことがある。ゲートの途中なら一緒に読み直す）。

| ステップ | 読むファイル |
|---|---|
| Step 1・2（スクリプト・テスト・SKILL.md のコマンドを書くとき） | `references/writing-scripts.md` |
| Step 2 の品質チェック、Step 3・7 の修正の後 | `references/quality-checks.md` |
| Step 3（自分のレビューと、独立サブエージェント） | 変更に関わる参照ファイルのすべて |
| Step 4〜8（PR 本文・ゲート・報告） | `references/review-and-gates.md` |

独立サブエージェントに参照ファイルは届かない。プロンプトに worktree の中の絶対パスを書いて読ませ、`CLAUDE.md` の決まりと同じ重みの
レビュー観点にする。

## スクリプトの場所

本文で名前だけを書いたスクリプトは、配置済みのスキルのものを `bash` と絶対パスで呼ぶ（`PATH` にも、このリポジトリの直下にも無い）。

- `gate-round.sh`・`request-gate-review.sh`: `~/.claude/skills/dev-cycle/scripts/`
- `gate-threads.sh`: `~/.claude/skills/fix-copilot-review/scripts/`
- `test-all.sh`・`suite-diff.sh`・`shellcheck-diff.sh`・`placeholder-diff.py`: 作業している worktree の直下（配置されない）

## 使わないもの

- CI 待ち（Step 5、`--wait-ci`・`--since` なしの `--ci-only`）。CI の代わりに品質チェックの結果を書く。`--ci-only --since` は、最後の push の後に
  Copilot のレビューを待つために使う
- 見た目の確認・同梱の言語での表示・E2E（Step 2-5、Step 3・7-4 の測り直し）。最終報告の「見た目」は「対象外」
- 記録用の `docs:` コミット。記録は `$(git rev-parse --path-format=absolute --git-common-dir)/dev-cycle/<ブランチ>/` に置く
  （worktree の中では `.git` がファイルなので、`.git/dev-cycle/…` のままでは作れない）
- `sequential`。Copilot は push のたびに自動でレビューするので、1 体ずつにならない（Codex のターンの間に届いた Copilot の指摘も、
  そのターンで仕分けることになる）。指定されたら、そう伝えて同時依頼で回してよいか確認する
- ローカル環境・`.nvmrc` の確認（どちらも無い）
- PR の途中の Obsidian のノートの更新。マージの後、配置（`install.sh`）と `main` の pull が済んでから 1 回書く
  （PR #113 では、マージまでに 4 回書いていた。新規 1 回、上書き 3 回）

## Step 0〜2: 作業ツリー

`dev-cycle` の `git switch main && git pull`・`git switch -c` の代わりに、`main` に触れず worktree を作る。

```bash
git fetch origin
git worktree list                 # 前の PR の分が残っていないか
git worktree add --no-track -b <ブランチ> <scratchpad の絶対パス>/<名前> origin/main
```

- `main` の作業ツリーに無関係な差分があっても、止まる条件にはしない（別の作業が残っていることが多い。触れなければよい）。
  差分の確認は、作った worktree で行う
- ブランチ名は `<type>/<短い説明>`（`fix/install-remaining-behaviors`、`feat/backlog-issue` など）
- 計画には「コミット・push・PR 作成まで行う」と書く。ユーザーがスキル名を挙げずに頼んだとき（自動で起動したとき）は、
  その承認を commit・push の指示とする
- Bash の作業ディレクトリは、呼び出しのたびに `main` の側へ戻る。変数も残らない。git・テスト・このスキルのスクリプトを呼ぶ行は、
  毎回 `cd <worktree の絶対パス> && …` で始める。`cd "$W"` とは書かない（zsh では、`W` が空でも失敗せず、`main` のテストを流して通る）
- 状態ファイルに「作業ツリー: <絶対パス>」の行を足す

**`resume` / `fix`**: セッションは `main` で始まるので、今のブランチの名前では状態ファイルが見つからない。
次の一覧から「完了」でないもの（`fix` では指定された PR のもの）を選ぶ。複数あれば確認する。

```bash
find "$(git rev-parse --path-format=absolute --git-common-dir)/dev-cycle" -name dev-cycle.md -not -path '*/archive/*'
```

「作業ツリー:」のパスが無ければ、`git worktree prune` の後に `git worktree add <新しい絶対パス> <ブランチ>` で作り直し、その行を書き換える。

## Step 2・3・7: 品質チェック

全スイート（名前を渡さない `test-all.sh --matrix`。3〜5 分）を流すのは、次の 2 回にする。どちらも最終の HEAD で流し、
報告に書く件数はその出力から取る。

- **PR を作る直前**: review-loop の APPROVE の後、Step 4 の push の前
- **最終報告の直前**: PR を作った後にコミットを足したとき。「最後の push の後」の待ちと並べて流してよい

落ちたら直してコミットし、流し直す（最終報告の直前に落ちたら、直した分を次のラウンドとして push する）。

その間（Step 2 の実装、review-loop とゲートの修正）は、コミットの前に、変えたスキルの名前を渡して 1 回流す。
コミットの後には流し直さない（PR #113 は 77 行の文面の変更で、状態ファイルに残る全スイートの実行が 6 回あった）。
`install.sh`・`test-all.sh` とそのテスト（`test-install*.sh`・`test-test-all.sh`）を変えたときは、その間も名前を渡さずに流す
（名前を渡すと、直下の `test-*.sh` は流れない）。`shellcheck-diff.sh`・`placeholder-diff.py`・`suite-diff.sh` とそのテストだけを変えたときは、
その間はそのテスト（`test-shellcheck-diff.sh`・`test-placeholder-diff.sh`・`test-suite-diff.sh`）だけを、`bash` と `/bin/bash` で流す（`placeholder-diff.py` は
`PYTHON=/usr/bin/python3` でも。ほかのスイートはこの 3 つを使わない。PR #115 では全スイートを 8 回流した）。テストの無いスキル（`test-all.sh` は
その名前を exit 2 で断る）と `.claude/skills/` だけを変えたときは、その間に流すスイートは無い。

出力は作業ツリーの外のファイルに書く。全スイートは `run_in_background` で流す。スキルの名前は、1 つずつ単一引用符で囲んで、
いくつでも並べられる（`'dev-cycle' 'review-loop'`。1 組の引用符に 2 つ入れると、`test-all.sh` は 1 つの名前として読み、exit 2 で断る）。

```bash
cd '<worktree の絶対パス>' && bash test-all.sh --matrix --all-checks '<変えたスキル>' > '<ログ>' 2>&1; echo "EXIT=$?" >> '<ログ>'   # その間。コミットの前に 1 回
cd '<worktree の絶対パス>' && bash test-all.sh --matrix --all-checks > '<ログ>' 2>&1; echo "EXIT=$?" >> '<ログ>'                    # 2 回の全スイート。commit: の行まで読む
cd '<worktree の絶対パス>' && bash suite-diff.sh '<修正前のコミット>' '<変えたスキル>' '<test-x.sh>'                                  # テストを足したとき。旧版で落ちるか
```

`--all-checks` は、スイートの後に `shellcheck-diff.sh`（渡したスキル。名前が無ければ `origin/main` から変わったスキル）・`placeholder-diff.py`・
`git diff --check`・Python の構文（`--matrix` では 2 つの python3 で）を調べ、どれかが落ちれば exit 1 で終わる。空白だけの変更は `NOTE:` の行で
知らせるだけなので、`EXIT=0` でも読む。テストの無いスキルと、`test-all.sh` を流さない変更（`.claude/skills/` だけ、直下の 3 本だけ）では、
コミットの前に、次を 1 つずつ流す（最後の 2 つの `--stat` が違えば、空白だけの変更がある。未追跡のファイルは出ないので、先に `git add` する）。

```bash
cd '<worktree の絶対パス>' && bash shellcheck-diff.sh '<変えたスキル>'       # スキルの *.sh を変えたとき
cd '<worktree の絶対パス>' && python3 placeholder-diff.py                   # *.md を変えたとき
cd '<worktree の絶対パス>' && git diff --merge-base origin/main --check
cd '<worktree の絶対パス>' && git diff --merge-base origin/main --stat && git diff --merge-base origin/main -w --stat
```

- `*.md` のコマンドを足した・直したときは、`placeholder-diff.py` が exit 0 で終わることを確かめる。exit 1 は、単一引用符の外か、バッククォートの中の `<…>` が
  旧版より増えたという意味で、行を挙げる（見るものと見ないものは `references/quality-checks.md`）
- 足したテストは旧版にも当て（`suite-diff.sh`）、足した守りには変異を当てる（どちらも `references/quality-checks.md`）
- review-loop とゲートの修正の後は、変異の一覧を最終の HEAD で流し直す
- `CHANGELOG.md` の `[Unreleased]` に書く。新しいスキルは `README.md` の一覧にも足す

## Step 4: PR

review-loop の APPROVE の後に push して PR を作る。Copilot は PR を作った時点で依頼済みになる。

```bash
cd <worktree の絶対パス> && bash ~/.claude/skills/dev-cycle/scripts/gate-round.sh push     # 出力の T= を控える
cd <worktree の絶対パス> && gh pr create --base main --title "<type>(<skill>): <summary>" --body-file <本文ファイル>
```

本文に入れるもの: 変更概要 / issue の案から変えた点 / テスト内容（測ったコミットと件数） / review-loop の要約 /
今回は直さない指摘 / マージ後に確認する項目（あれば）。

件数（スイート・テスト・変異）は「テスト内容」の 1 か所だけに、測ったコミットと一緒に書き、「ゲートの後の件数は最終報告の前に直す」と添える。
ほかの節には書かない。ゲートの間は直さず、最終報告の前に 1 回直す（Step 8）。

## Step 6・7: ゲート

Codex は依頼し、Copilot は待つだけにする。2 つを別々の Bash（`run_in_background`、timeout 1800000ms）で並べ、それぞれの `EXIT=` と
`CODEX=`・`COPILOT=` の行を読む。

```bash
# 1 つ目の呼び出し
cd <worktree の絶対パス> && bash ~/.claude/skills/dev-cycle/scripts/request-gate-review.sh <N> --since <T> --codex-only --request-codex > <ログ 1> 2>&1; echo "EXIT=$?" >> <ログ 1>
# 2 つ目の呼び出し
cd <worktree の絶対パス> && bash ~/.claude/skills/dev-cycle/scripts/request-gate-review.sh <N> --since <T> --wait-only --copilot-only > <ログ 2> 2>&1; echo "EXIT=$?" >> <ログ 2>
```

| 場面 | Codex（未収束のとき） | Copilot（未収束のとき） |
|---|---|---|
| G1 | `--codex-only --request-codex` | `--wait-only --copilot-only` |
| G2 以降（前のラウンドで push した） | 同じ | 同じ |
| G2 以降（push していない。`T` を取り直す） | 同じ | `--copilot-only`（自動では付かないので依頼する） |

push に付いた自動のレビューも、Copilot の 1 回に数える（上限は 3 回）。

**修正があるラウンドの順番**（`dev-cycle` の Step 7-4〜7-7 を、本文を push の前に直す形に並べ替えたもの）:

1. 修正し、変えたスキルの分の品質チェックを通す（上の「Step 2・3・7」。全スイートは流さない）
2. 確認ゲートで止まる（`auto-commit` のときだけ、報告を出して進む）
3. コミットする。テストは流し直さない。変異の一覧は最終の HEAD で流し直し、落ちたら 1 へ戻る（長い変異は push の後でもよいが、
   結果は最終報告の前に本文へ書く）
4. 保留にした指摘があれば、PR 本文の「今回は直さない指摘」に足す（下の `body`）。自動のレビューは push の数秒後に始まり、
   その時の本文を読む。次の push が失敗したら、本文を元に戻す。件数はここでは直さない（最終報告の前に 1 回。Step 8）
5. push する（下の `push`）。detached の worktree では、`push` の後ろにブランチ名を渡す（下の 3 行目）。HEAD をリモートのそのブランチへ送り、
   stderr に `gate-round: detached HEAD: pushing HEAD <sha> to <ブランチ> on origin` と出す（出力は `2>&1` で読む）。
   `gate-round:` で始まる行で断られたとき（exit は 0 でない）は、その行に従い、素の `git push` で回り道をしない
   （マージ済みの PR・既定のブランチ・リモートに無い名前を断っている）
6. 返信・Resolve・サマリコメントを出す（下の `publish`）。サマリコメントのテスト結果には、このラウンドで流したもの
   （スキルの分。コミットの前）をそのまま書き、全体の件数は書かない

```bash
cd <worktree の絶対パス> && bash ~/.claude/skills/dev-cycle/scripts/gate-round.sh body <N> <本文ファイル>
cd <worktree の絶対パス> && bash ~/.claude/skills/dev-cycle/scripts/gate-round.sh push
cd <worktree の絶対パス> && bash ~/.claude/skills/dev-cycle/scripts/gate-round.sh push <ブランチ>     # detached の worktree
cd <worktree の絶対パス> && bash ~/.claude/skills/dev-cycle/scripts/gate-round.sh publish <N> --summary <FILE> --done <THREAD_ID>=<返信> --hold <THREAD_ID>=<返信> --since <T>
```

**最後の push の後**（`dev-cycle` の Step 8-1 の代わり。依頼していないレビューも回数に数える点が違う）: 自動のレビューは、Copilot が収束した後の push にも、上限の後の push にも付き、届くまで数分かかる。
まだ待っていない push があれば、最終報告の前に、その `T`（複数あれば、いちばん古い `T`）で
`request-gate-review.sh <N> --ci-only --since <T>` を流し（timeout 4600000ms。`EXIT=3`・`CI=none` で終わるのが正常で、`COPILOT-AUTO=` の行を読む。
`--wait-only` は今の HEAD へのレビューしか数えない）、`gate-threads.sh` の `status`・`list`・`bodies` を同じ `T` で取り直して、届いた指摘を仕分ける。届いたレビューは、上と同じく 1 回に数える。
Medium 以上があれば、上限の前なら次のラウンドとして直す。上限の後なら、直すか、ここで終えるかを
AskUserQuestion で確認する（直して push するとまたレビューが付き、終わりが無い。PR #95 では上限の後に 3 本続いた）。Low だけなら保留にする。

## Step 8 とその後

- PR を作った後にコミットを足したときは、最終の HEAD で全スイートを流す（「Step 2・3・7」の 2 回目）。件数・変異の結果は、
  その出力から数え直して PR 本文と最終報告に書く。PR 本文の件数を直すのは、この 1 回
- 最終報告は PR のコメントに 1 件。マージはしない
- 最終報告を書く前に、上の「最後の push の後」を済ませる
- 配置（`bash install.sh <スキル>`）はマージの後に `post-merge` で行う。レビュー中は配置しないので、ゲートのスクリプトも
  配置済みの版が動く
- `.claude/skills/skill-cycle/` は `install.sh` の対象ではない。マージして `main` を pull すれば、そのまま使える
