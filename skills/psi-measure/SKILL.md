---
name: psi-measure
description: PageSpeed Insights（pagespeed.web.dev）で URL を Claude in Chrome から複数回（既定 3 回）計測し、モバイル・デスクトップそれぞれのスコアと LCP・FCP・TBT・CLS・Speed Index の中央値を表にまとめるスキル。抽出用の JS と集計スクリプト（psi-median.py）を同梱し、改善前の計測との比較、中央値の回のレポートへのリンク、ばらつきの警告、LCP の内訳と残っている指摘の取得までを行う。PSI の API はキー無しだと 1 日の上限ですぐ失敗するので、ブラウザー版で測る。「PSI を計測して」「PageSpeed Insights で測って」「スコアの中央値を出して」「3 回計測して」「改善前後を比較して」「デプロイ後の PSI を記録して」などと言われたら使う。
---

# psi-measure — PageSpeed Insights を複数回計測して中央値を出す

PSI のスコアは 1 回ごとに大きくぶれる（実例: 同じページでモバイル 73〜85、デスクトップ 78〜98）。
1 回の結果で判断せず、**3 回（ばらつきが大きければ 5 回）測って中央値**を使う。
計測は pagespeed.web.dev を Claude in Chrome で開いて行い、数値の読み取りと集計はスクリプトに任せる。手で数値を書き写さない。

```bash
D=~/.claude/skills/psi-measure/scripts
python3 -I "$D/psi-median.py" runs.jsonl                         # 中央値の表（Markdown）
python3 -I "$D/psi-median.py" runs.jsonl --baseline before.jsonl # 改善前との比較列を足す
python3 -I "$D/psi-median.py" runs.jsonl --format json           # 集計結果を JSON で
```

| ファイル | 役割 |
|---|---|
| `scripts/extract-report.js` | 結果画面に貼って実行する。両方のレポートのスコアと 5 指標がそろうまで待ち（最大 40 秒。`javascript_tool` の 45 秒の打ち切りより短くしてある）、1 回分を JSON 1 行で返す |
| `scripts/extract-details.js` | 中央値の回のレポートで実行する。LCP の内訳（画像なら TTFB / 読み込み開始の遅れ / 読み込み時間 / 描画の遅れ、テキストなら TTFB / 描画の遅れ）と、合格していない監査の一覧を返す |
| `scripts/psi-median.py` | JSON の行を集計する。中央値・中央値の回へのリンク・ばらつきの警告・改善前との差。重複・使い回し・エラーの回は除外する |
| `scripts/test-psi-median.sh` | 集計スクリプトのシナリオテスト（ネットワーク不要） |
| `scripts/test-extract.sh` | 2 つの抽出スクリプトを作り物の DOM で動かすテスト（node だけで動く。ブラウザー・ネットワーク不要） |

## 手順

### 1. 計測の条件を決める

- **URL**: ユーザーが言った URL をそのまま使う。**クエリ文字列（`?run=2` など）を足さない**。ページキャッシュを素通りして、
  訪問者が見ているものと別のページを測ることになる（キャッシュが温まっていない回は TTFB とスコアが悪く出る）。
- **回数**: 既定 3 回。改善の効果を判定する計測や、ユーザーが回数を指定したときはそれに従う。
- **比較の基準**: 改善前の計測が残っていれば `--baseline` に渡す（6 の「記録の残し方」で残した JSON の行を使う）。
- 計測結果の置き場所: セッションの scratchpad に `psi-<ホスト名>-<日付>.jsonl` を作る（scratchpad が無ければ `mktemp`）。

### 2. ブラウザーを準備する

Claude in Chrome のツールは 1 回の ToolSearch でまとめて読み込む
（`tabs_context_mcp, tabs_create_mcp, navigate, javascript_tool, computer, browser_batch, tabs_close_mcp`。`computer` は回の間の待ちに使う）。
`tabs_context_mcp` で状況を確かめ、計測用に新しいタブを作る。

- **PSI の UI は日本語か英語で開く**。抽出スクリプトが読めるのはこの 2 つの表記だけで、小数点がカンマの言語（ドイツ語・フランス語など）では
  `1,1 s` を桁区切りとみて 11 秒と読み、エラーにならない。ブラウザーがそれ以外の言語なら、手順 3 の URL と手順 5 で開くリンクの末尾に `&hl=en` を付ける
  （2026-12-15 に、`&hl=en` で英語の UI になり、抽出スクリプトが読めることを確かめた）。

### 3. 1 回ずつ計測して記録する

`scripts/extract-report.js` を Read で読み、**中身をそのまま** `javascript_tool` の `text` に渡す（書き換えない）。
1 回分は `browser_batch` で次をまとめて実行する。0 は 2 回目からだけ入れる。**1 回の `browser_batch` には 1 回分だけを入れる**
（`browser_batch` には全体の時間の上限もあり、何回分も詰めると、途中までの結果も含めてすべて返ってこない。落とし穴を参照）:

0. （2 回目から）`computer` の `{"action": "wait", "duration": 10, "tabId": <タブの ID>}` を 6 つ並べる（`wait` は 1 回 10 秒まで）。前の回から 60 秒あける（下の「回の間は 60 秒あける」）
1. `navigate` で `https://pagespeed.web.dev/analysis?url=<URL を encodeURIComponent したもの>&form_factor=mobile`
2. `javascript_tool` で extract-report.js（レポートが出るまでスクリプト自身が最大 40 秒待つので、1 と 2 の間に `wait` を挟まなくてよい）

分析には 30〜60 秒かかるので、40 秒では出ず `"error":"timed out after 40s …"` が返ることがある（レポートが途中まで描画されていても、スコアと 5 指標がそろうまでは出ていない扱い）。そのときは**行を追記せず**、
`navigate` し直さずに同じタブで extract-report.js だけをもう一度実行する（2026-11-26 の okatora-shop の計測で、
上限が 150 秒だったころは 1 回目が `javascript_tool` の 45 秒の打ち切りで失敗し、`browser_batch` も止まった）。
上限が 40 秒の今も、抽出が 45 秒の打ち切り（`CDP sendCommand "Runtime.evaluate" timed out after 45000ms`）で終わり、`browser_batch` がそこで止まることがある
（2026-12-25 の example.com で 1 回。マシンの load average が 100 を超えていた）。このときも `navigate` や `browser_batch` をやり直さず、
同じタブで extract-report.js だけを実行すれば、その回の行が取れる。

返ってきた 1 行を、そのまま JSONL に追記する（引用符で壊れないよう、区切りを引用したヒアドキュメントを使う）:

```bash
cat >> "$RUNS" <<'JSON'
{"reportPath":"/analysis/https-example-com/abc123","capturedAt":"2026/11/24 12:13:22","error":null,"mobile":{…},"desktop":{…}}
JSON
```

- **前の回と `reportPath` が同じ**なら、PSI が前の回の結果を使い回している。**`reportPath` が変わっていても、中身が前の回と同じことがある**ので、
  12 個の値（両方のスコアと 5 指標）と `capturedAt` も見比べる。12 個の値がすべて同じで、`capturedAt` から 60 秒以上離れていると確かめられない
  （差が 60 秒未満、どちらかが null・日時として読めない、分までの日時で 60 秒未満かもしれない）なら使い回しとみる。
  行はそのまま追記してよい（集計スクリプトが警告を出して除外する。生データにも記録が残る）。手順 0 の待ちを入れて測り直す。
  - `capturedAt` は PSI がレポートに付ける日時（分析を始めたときの時刻だった。下の「回の間は 60 秒あける」）で、秒まである（日本語の UI は `2026/12/15 11:52:16`、英語の UI は `Report from Dec 15, 2026, 11:52:16 AM`。
    どちらも 2026-12-15 に実際のレポートで確かめた）。抽出スクリプトはその行の形に行頭から一致させるので、ページ内のほかの日時は取らない。
    その行が無いときは Lighthouse の `Captured at …`（分まで。日本語の UI では `Captured at 2026年12月15日 11:52 JST`）を返す。
    2026-12-15 より前の抽出スクリプトは、英語の UI では Lighthouse の `Captured at Dec 15, 2026, 11:52 AM GMT+9`（分まで）を返していた。
    その行も集計できるが、分までの日時は差が 1 分だと 1〜119 秒のどれか分からないので、値が同じなら除外される
    （2026-12-15 の英語の UI の実データでは、69 秒離れた独立の回〔11:54:42 と 11:55:51〕が `11:54 AM` と `11:55 AM` になり、この形では除外された）。
    秒までの日時と比べるときは、分までの日時を「その時刻から 59 秒後までのどこか」（秒の切り捨て）として、ありうる差の最小と最大で決める。
    `12:00:00` と `12:01` は 60〜119 秒なので別の計測として数え、`12:00` と `12:01:00` は 1〜60 秒なので除外する
    （秒までの行と分までの行が 1 つのファイルに混ざったときだけ起きる）。PSI の行と Lighthouse の行が同じ時刻を指し、Lighthouse の側が秒を切り捨てている、
    という前提で比べている。2026-12-25 の日本語の UI の 3 つのレポートでは、PSI の行が 7:46:31・7:48:13・7:50:06、Lighthouse の行が 7:46・7:48・7:50 で、
    前提と食い違わなかった（2 つが同じ時刻なら、31 秒が 7:46 なので四捨五入ではない。59 秒に近い例は見ていない）。
  - 60 秒は観測した間隔から決めた。2026-11-26 の使い回しは前の回の 42 秒後の `capturedAt` で返り（待ちを入れずに始めた回）、独立の回どうしは 80 秒以上離れていた。
  - 表示の値は丸められている（0.1 秒・CLS は小数 3 桁）ので、速くて安定したサイトでは独立した回でも 12 個がそろうことがある。
    `capturedAt` が 60 秒以上離れていれば、集計スクリプトは別の計測として数え、警告だけ出す。手順 0 の待ちを入れた回は、独立の回も使い回しも 60 秒以上離れるので、除外されずこの警告になる。
    警告が出たら、ほかの回どうしの値を見比べる。ほかの回はスコアや指標が回ごとに違うのに、その回だけが前の回と 12 個とも同じなら、使い回しを疑って測り直す。
    すべての回がそろっているなら、安定したサイトとみてそのまま使う。
- **`error` が null でない**（Lighthouse のエラー。`timed out` が 3 回続いた、つまり約 2 分待ってもレポートが出ないときを含む）回は、1 回だけ測り直す。行はそのまま追記してよい（集計で除外される）。
  - PSI が「`<URL>` を解決できません。URL が有効かどうかを確認してください。」と返すことがある（2026-11-26 の anchor-base-ec。サイトは正常に応答していた）。
    抽出スクリプトはこれをエラーとして返すので、`curl` でサイトが応答することを確かめてから、手順 0 の待ちを入れて測り直す。英語の UI での文言は未確認で、その場合は `timed out` で終わる。
- **回の間は 60 秒あける**（手順 0）。1 回の計測そのものには 30〜60 秒かかる。下の 1・2 つ目があける理由で、3 つ目は待ちの作り方。
  - **使い回しを避ける**。2026-11-25・26 の anchor-base-ec の計測で、使い回しが 1 回ずつ起きた。
    26 日の例では、前の回の直後に始めた回（42 秒後に返ってきた）が使い回しだった。そのあと待ちを入れて始めた 2 回は、
    どちらも新しい結果だった（85 秒以上待った回と、40 秒待った回。40 秒で足りたと確かめたのは 1 回だけ）。
    60 秒待っても使い回されたときは、`capturedAt` が前の回から 60 秒以上離れるので集計スクリプトは除外せず、値が同じという警告だけを出す（上の見分け方で測り直すか決める）。
  - **独立の回が除外されないようにする**。`capturedAt` には分析を始めたときの時刻が入っていた（2026-12-25 の example.com で、`navigate` の直後に取った時刻が 7:46:30、
    `capturedAt` が 7:46:31、抽出が返ったのが 7:46:43。時刻を並べて確かめたのはこの 1 回）。前の回の抽出が返ってから 60 秒待って `navigate` すれば、
    前の回の `capturedAt` から 60 秒以上離れる。待ちが短いと、値のそろう安定したサイトでは独立の回が使い回しとして除外される
    （2026-12-15 の example.com では、待ち 23 秒の独立の 2 回が 53 秒差〔11:53:49 と 11:54:42〕だった。この 2 回は値が違ったので除外されていない。値がそろえば除外される差）。
    2026-12-25 の example.com で、前の回の抽出の直後に手順 0 から始めた回の `capturedAt` は、前の回の 102 秒後（8:05:05 と 8:06:47）だった。
  - **待ちは `computer` の `wait` で作る**（1 回 10 秒までなので 6 回）。ページの JS を使わずに待つ。2026-12-25 に 2 回測って 60.0 秒と 60.2 秒で、
    60.2 秒の回は抽出の直後で、ページのタイマーが遅れている最中だった（その 60 秒に、ページの 1 秒おきのタイマーは 48 回しか動かなかった）。
    `javascript_tool` の `setTimeout` では待たない。レポートが出た直後のページではタイマーが遅れ、28 秒の待ちが 40.6 秒かかった回と、
    45 秒の打ち切りに当たって `browser_batch` が止まった回があった（同じ日。1 秒おきのタイマーに最長 10 秒の空き。レポートが出て約 2 分後は 30 秒の待ち 4 回の遅れが 0.02〜1.1 秒、
    約 3 分後は 15 秒の待ち 4 回の遅れが 0.1〜0.2 秒だった。10 コアのマシンの load average が 39〜118 と高い中での計測で、ページのせいか負荷のせいかは分けていない）。

### 4. 集計する

```bash
python3 -I ~/.claude/skills/psi-measure/scripts/psi-median.py "$RUNS" [--baseline "$BEFORE"] [--lang en]
```

- 中央値は**下側の中央値**（`median_low`）。どの数値も、実際にどれかの回で出た値になる。指標ごとに独立して中央値を取る。
- 標準エラー出力の警告（重複・使い回し・エラーの回・有効な回が 3 回未満・値が前の回と同じだが計測日時が離れている回・読めなかった指標がある）を必ず読む。除外で有効な回が予定の回数に足りなくなったら、その分を測り足す。
  読めなかった指標の警告（「LCP は 3 回のうち 2 回の値だけで中央値を出した」など）が出たら、その指標の中央値は表の回数より少ない回から出ている。報告に添える。
- **スコアの幅が 10 点を超えた**（表の下に `>` の警告が出る。`--format json` では標準エラー出力と `warnings` に出る）ら、2 回足して 5 回にするかをユーザーに提案する。
  幅の基準は `--spread N` で変えられる。
- `--baseline` のファイルに使える回が 1 つも無い（空・すべてエラー）ときは、`baseline: no usable run` で exit 1 になる。基準のファイルを取り違えていないか確かめる。
- `--baseline` の差（`0.8 s（0.8 s → +0.0 s）` の 3 つ目）は、表に出ている値どうしの差。850 ms と 790 ms はどちらも `0.8 s` と表示されるので、差は `+0.0 s` になる
  （丸める前の差の -60 ms を丸めた `-0.1 s` にはしない）。表示が同じなら差は 0、違えば表示の 1 単位（0.1 秒・1 ms・CLS は 0.001）以上になる。

### 5. 原因を読む（必要なとき）

「なぜ遅いか」を求められたとき、または目標に届かなかったときだけ行う。

1. 集計の「中央値の回のレポート」のリンクを `navigate` で開く（手順 2 で `&hl=en` を付けて測ったときは、このリンクの末尾にも `&hl=en` を付ける）
2. `scripts/extract-details.js` を貼って実行する。デスクトップを見るときは、先頭近くの `const FORM_FACTOR = 'mobile';` を `'desktop'` に変えて渡す
   - `"error":"report not rendered yet"` が返ったら、レポートの描画が終わっていない（`extract-details.js` は待たない）。`navigate` し直さず、
     同じタブで `scripts/extract-report.js` を実行してレポートがそろうのを待ち（最大 40 秒。返った行は計測の JSONL に追記しない）、
     `extract-details.js` をもう一度実行する（2026-12-15、`navigate` の 2 秒後に実行して `report not rendered yet` になり、この手順で読めた）
3. 読み方:
   - `lcpBreakdown` は**実測**（スロットリングなし）の内訳。スコアの LCP は**低速回線のシミュレーション**の値なので、
     実測の合計が小さいのにスコアの LCP が大きいときは、同時に読み込まれる重いもの（Web フォント・画像・スクリプト）と
     帯域を取り合っている疑いが強い。ネットワークの依存関係ツリーを見る
   - LCP 要素が画像なら `lcpBreakdown` は 4 つ（`ttfb`・`loadDelay`・`loadTime`・`renderDelay`）、テキストなら読み込みが無いので 2 つ（`ttfb`・`renderDelay`）。
     表の行がそれ以外の数のときは名前を付けずに `lcpRows`（ミリ秒の配列、表の順）で返すので、どの行が何かはレポートの表で確かめる
   - `loadDelay` が大きい → LCP 画像が見つかるのが遅い（`fetchpriority="high"`・preload・遅延読み込みの誤用）
   - `loadTime` が大きい → LCP 画像そのものが重い
   - `renderDelay` が大きい → レンダリングを止める CSS・フォント・JS
   - `insights` は合格していない監査の ID と推定削減量（`image-delivery-insight 287 KiB` など）

### 6. 報告と記録

- ユーザーには集計の表をそのまま見せ、中央値の回のリンクと警告を添える。数値を丸め直したり書き換えたりしない。
- **issue や PR へのコメントは、投稿してよいか確認してから**行う（`gh issue comment <N> --body-file <ファイル>`）。
- **記録の残し方**: scratchpad はセッションが終わると消える。後で `--baseline` に使えるよう、コメントの末尾に
  計測の生データ（JSONL の全行）を `<details><summary>計測の生データ（JSONL）</summary>` 内のコードブロックで添える。
  次に比較するときは、そのコメントの生データを取り出してファイルにし、`--baseline` に渡す。
- 計測が終わったら作ったタブを閉じる。

## 落とし穴

- **PSI の API**（`pagespeedonline/v5/runPagespeed`）は、キーを渡さないと共有の 1 日の上限で `Quota exceeded` になることが多い。
  このスキルはブラウザー版だけを使う。
- **`javascript_tool` の結果は約 1,000 文字で切れる**。抽出スクリプトの出力は短く保ってある。JSON をその場で書き足さない。
  `extract-details.js` は 950 文字を超えると監査の一覧を後ろから削り、`"truncated": true` を付ける。
- **結果にクエリ文字列を含む URL があると、ツールが結果を返さない**（`BLOCKED: Cookie/query string data`）。
  抽出スクリプトは `location.pathname` だけを返し、`extract-details.js` は LCP 要素の HTML（`lcpElement`）からクエリ文字列を取り除く。`location.href` を返すコードを足さない。
- **`javascript_tool` は 1 回 45 秒で打ち切られる**（`CDP sendCommand "Runtime.evaluate" timed out after 45000ms`）。
  `setTimeout` で 90 秒待とうとすると失敗し、`browser_batch` の残りも実行されない。45 秒未満に分けても、打ち切りに当たることがある
  （2026-12-25、レポートが出た直後のページで 28 秒の待ちが打ち切られた。同じページでタイマーの遅れを見たが、ページのせいかマシンの負荷のせいかは分けていない）。
  待つだけなら `computer` の `wait` を使う（手順 3 の「回の間は 60 秒あける」）。
- **`browser_batch` には全体の時間の上限もある**。1 回分（60 秒の待ち・`navigate`・抽出で 1〜2 分）ずつに分ける。
  - 2026-12-25 の example.com で、1 回分（`wait` 6 回・`navigate`・抽出）の前後に時刻を取る `javascript_tool` を足した `browser_batch` は、全項目が成功し、
    前後の時刻の差は 107 秒だった（60 秒の待ちを引くと、`navigate` と抽出で約 47 秒）。最後の項目が 45 秒で打ち切られた約 131 秒の `browser_batch` も、それまでの項目の結果を返した。
  - 2026-11-26 の anchor-base-ec で、3 回分（約 4 分）を 1 回の `browser_batch` に入れたら「did not respond in time」になり、3 回分とも結果が返ってこなかった。
  - 取り戻し方: タブには最後の回のレポートが残っていることがある。`tabs_context_mcp` でタブの URL が `/analysis/<site>/<id>` なら、
    `navigate` せずに extract-report.js を実行すれば、その回の 1 行が取れる。それより前の回のレポートの URL は分からなくなるので、測り足す。
- **同じページで同じスクリプトを 2 回実行してもよい**。どちらも async 関数で包んであり、REPL のトップレベルに定数を残さない。
- **モバイルの判定は画面幅ではない**。PSI の結果画面は 1 回の分析でモバイルとデスクトップの両方を持ち、抽出スクリプトはタブパネルの
  `aria-labelledby`（`mobile_tab` / `desktop_tab`）で見分ける。ウィンドウの大きさを変える必要は無い。
- **CrUX（実際のユーザーのデータ）は扱わない**。アクセスの少ないサイトでは「データがありません」になる。このスキルが扱うのはラボデータ（Lighthouse）だけ。

## 検証

```bash
bash ~/Dev/claude-skills/skills/psi-measure/scripts/test-psi-median.sh "$HOME/Dev/claude-skills/skills/psi-measure/scripts/psi-median.py"
bash ~/Dev/claude-skills/skills/psi-measure/scripts/test-extract.sh   # 既定で同じフォルダーの extract-report.js・extract-details.js
node --input-type=module --check < ~/Dev/claude-skills/skills/psi-measure/scripts/extract-report.js
node --input-type=module --check < ~/Dev/claude-skills/skills/psi-measure/scripts/extract-details.js
```

抽出スクリプトは pagespeed.web.dev の DOM（`.lh-root`、`.lh-metric#<監査 ID>`、`a.lh-gauge__wrapper[href="#performance"]`、
タブパネルの `aria-labelledby`）に依存する。PSI の画面が変わって値が `null` になったら、結果画面で
`document.querySelectorAll('.lh-root').length` と各要素の有無を確かめて直す（2026-11-24 に日本語 UI で、2026-12-15 に英語 UI〔`&hl=en`〕で確認済み。
英語 UI では、テキストが LCP のページ〔example.com〕で `lcpBreakdown` が `ttfb`・`renderDelay` の 2 つになること、`timed out` の後に同じタブで実行し直すと
同じ `reportPath` の完全な行が返ることも確かめた。時間切れは `TIMEOUT_MS` を 1 秒にした写しで起こした。途中まで描画されたレポートは、1〜2 秒ごとに見ても現れなかった）。
