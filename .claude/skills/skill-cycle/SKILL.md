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
- `test-all.sh`・`shellcheck-diff.sh`: 作業している worktree の直下（配置されない）

## 使わないもの

- CI 待ち（Step 5、`--wait-ci`・`--ci-only`）。CI の代わりに品質チェックの結果を書く
- 見た目の確認・同梱の言語での表示・E2E（Step 2-5、Step 3・7-4 の測り直し）。最終報告の「見た目」は「対象外」
- 記録用の `docs:` コミット。記録は `$(git rev-parse --path-format=absolute --git-common-dir)/dev-cycle/<ブランチ>/` に置く
  （worktree の中では `.git` がファイルなので、`.git/dev-cycle/…` のままでは作れない）
- `sequential`。Copilot は push のたびに自動でレビューするので、1 体ずつにならない（Codex のターンの間に届いた Copilot の指摘は、
  次の `T` より前なので `gate-threads.sh list` に出ない）。指定されたら、そう伝えて同時依頼で回してよいか確認する
- ローカル環境・`.nvmrc` の確認（どちらも無い）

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

コミットの前に一度流して落ちるものを直し、コミットの後に、最終の HEAD で流し直す。報告に書く件数は、コミットの後の出力から取る。
出力は作業ツリーの外のファイルに書く。`--matrix` は 3〜5 分かかるので `run_in_background` で流す。

```bash
cd <worktree の絶対パス> && bash test-all.sh --matrix > <ログ> 2>&1; echo "EXIT=$?" >> <ログ>   # commit: の行まで読む
cd <worktree の絶対パス> && bash shellcheck-diff.sh <変えたスキル>...                            # スキルの *.sh を変えたとき
```

- 足したテストは旧版にも当て、足した守りには変異を当てる（どちらも `references/quality-checks.md`）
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

1. 修正し、コミットの前の品質チェックを通す
2. 確認ゲートで止まる（`auto-commit` のときだけ、報告を出して進む）
3. コミットし、最終の HEAD で品質チェックを流し直す。落ちたら 1 へ戻る。長い変異は push の後でもよいが、結果は最終報告の前に本文へ書く
4. PR 本文の件数と「今回は直さない指摘」を直す（下の `body`）。自動のレビューは push の数秒後に始まり、
   その時の本文を読む。次の push が失敗したら、本文を元に戻す
5. push する（下の `push`）。detached の worktree では、`push` の後ろにブランチ名を渡す（下の 3 行目）。HEAD をリモートのそのブランチへ送り、
   stderr に `gate-round: detached HEAD: pushing HEAD <sha> to <ブランチ> on origin` と出す（出力は `2>&1` で読む）。
   `gate-round:` で始まる行で断られたとき（exit は 0 でない）は、その行に従い、素の `git push` で回り道をしない
   （マージ済みの PR・既定のブランチ・リモートに無い名前を断っている）。
   配置済みの `gate-round.sh` が古い（issue #103 の前の版）と、この行が出ないまま、exit 0 で `HEAD=`・`T=` が出るか、
   git 自身のエラー（`src refspec <ブランチ> does not match any`、`! [rejected] … (non-fast-forward)` など）で止まる。
   そのときだけ、その `HEAD=`・`T=` は使わず、
   `date -u +%Y-%m-%dT%H:%M:%SZ` で `T` を取ってから、`cd <worktree の絶対パス> && git push origin HEAD:<ブランチ>` で push する
6. 返信・Resolve・サマリコメントを出す（下の `publish`）

```bash
cd <worktree の絶対パス> && bash ~/.claude/skills/dev-cycle/scripts/gate-round.sh body <N> <本文ファイル>
cd <worktree の絶対パス> && bash ~/.claude/skills/dev-cycle/scripts/gate-round.sh push
cd <worktree の絶対パス> && bash ~/.claude/skills/dev-cycle/scripts/gate-round.sh push <ブランチ>     # detached の worktree
cd <worktree の絶対パス> && bash ~/.claude/skills/dev-cycle/scripts/gate-round.sh publish <N> --summary <FILE> --done <THREAD_ID>=<返信> --hold <THREAD_ID>=<返信> --since <T>
```

**最後の push の後**: 自動のレビューは、Copilot が収束した後の push にも、上限の後の push にも付き、届くまで数分かかる。
まだ待っていない push があれば、最終報告の前に、その `T`（複数あれば、いちばん古い `T`）で
`--wait-only --copilot-only` を流し、届いた指摘を仕分ける。届いたレビューは、上と同じく 1 回に数える。
Medium 以上があれば、上限の前なら次のラウンドとして直す。上限の後なら、直すか、ここで終えるかを
AskUserQuestion で確認する（直して push するとまたレビューが付き、終わりが無い。PR #95 では上限の後に 3 本続いた）。Low だけなら保留にする。

## Step 8 とその後

- 件数・変異の結果は、最終の HEAD の出力から数え直して PR 本文と最終報告に書く
- 最終報告は PR のコメントに 1 件。マージはしない
- 最終報告を書く前に、上の「最後の push の後」を済ませる
- 配置（`bash install.sh <スキル>`）はマージの後に `post-merge` で行う。レビュー中は配置しないので、ゲートのスクリプトも
  配置済みの版が動く
- `.claude/skills/skill-cycle/` は `install.sh` の対象ではない。マージして `main` を pull すれば、そのまま使える
