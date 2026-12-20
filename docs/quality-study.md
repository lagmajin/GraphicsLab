# 低サンプル映像の画質実験

次の研究テーマは[ボリュームレンダリング研究計画](volume-rendering-plan.md)を参照。

初期設定は変更していない。DX12 の `tools/render_sequence.ps1` で使う研究用オプション。比較ページは外部通信不要。2 手法と高サンプル参照を並べ、1・2・4・8・16 spp を切り替え、コマ送り、連続表示、全枚平均を比較できる。

- [環境照明のサンプル配置・PT 再利用・ニューラルキャッシュ](../captures/quality-study/lighting/index.html)
- [ガラス球と集光](../captures/quality-study/glass/index.html)
- [塗装のグリント](../captures/quality-study/glints/index.html)

## 試し方

```powershell
$common = @{ Width=640; Height=360; Frames=8; Samples=4; Seed=317; Exr=$true; NoDenoise=$true; FramesOnly=$true; GpuTiming=$true }
./tools/render_sequence.ps1 @common -Scene environment_lights -TemporalZ -RestirPT -OutDir "$env:TEMP/tz-pt"
./tools/render_sequence.ps1 @common -Scene environment_lights -TemporalZ -PtMutation -OutDir "$env:TEMP/tz-mutation"
./tools/render_sequence.ps1 @common -Scene caustic_ref -SunManifold -SpectralBands -Abbe 55 -OutDir "$env:TEMP/glass-bands"
./tools/render_sequence.ps1 @common -Scene layered_sweep -Glints -FlakeScale 0.003 -OutDir "$env:TEMP/glints"
python tools/neural_cache.py scenes/environment_lights.json "$env:TEMP/cache-training" --shell (Get-Process -Id $PID).Path
./tools/render_sequence.ps1 @common -Scene environment_lights -NeuralCache "$env:TEMP/cache-training/cache.json" -OutDir "$env:TEMP/nrc"
```

### サンプルの時空間配置

`-TemporalZ` は [Z++](https://research.nvidia.com/labs/rtr/publication/ahmed2026zpp/) の時間インターレース（式 3・5）を 2 次元に限定して導入。Morton 順の 4 分木で親ごとに子を置換し、フレーム番号から作るマスクで Sobol 列のブロックを交換する。カメラジッターと一次拡散方向に別の置換を使用。balanced モードの固定 2 冪 spp 用。論文の非一様環境分布、3 次元列、STZ は含まない。画素の補完性が高くても動画の差分が増えることがあり、平均像と個別フレームを分けて見る。

### 再利用経路の変異

`-PtMutation` は [Decorrelating ReSTIR Samplers via MCMC Mutations](https://research.nvidia.com/publication/2024-07_decorrelating-restir-samplers-mcmc-mutations) を参考にした一世代 PT リプレイの実験。履歴を使える場合だけ受光点で元の経路と提案を再生。75% は 24 ビット周期の拡散座標の局所変異、25% は広域の移動とシードの XOR。正のスコア t = 1 + peak/(0.1 + peak) を使い、対称な提案を仮定して min(1,t'/t) で採択し、採択時は元の重みに t/t' を掛ける。元のリザーバをフィードバックする仕組みは変えない。既存の履歴判定や誘導分布を含む全体の不偏性は保証しない。

`-PtExpected` は追加のレイを増やさず、元の寄与と採否を確率で積分した寄与を半々で混ぜる。いずれも通常の PT 再利用に対し有効な履歴 1 件につき追加で 1 経路を評価。接続型 PT との併用は不可。

### 屈折を通る太陽光

`-SunManifold` は [Manifold Next Event Estimation](https://doi.org/10.1111/cgf.12681) に着想を得た方向空間の射撃法。初期方向をサンプルした太陽方向とし、Snell の法則で 4 面まで追跡。出射方向の残差を接平面に射影し、2 本の片側差分で 2×2 ヤコビアンを求め、最大 6 回の Newton 反復で補正する。収束時は入射側の方向で BSDF と余弦を評価し、透過率・吸収・立体角変換 1/|det J| を掛ける。屈折鎖の途中で物体や入出順が変わると棄却。平滑な非入れ子の誘電体と太陽を対象とする。

単一解の探索で全解を列挙しない。初期レイが外れる解や全反射、入れ子、粗い屈折には不完全。変換係数を 12 に制限するため、集光の強さにバイアスがある。従来のフォトン加算と手続き模様は同時には使わない。点光源や発光体の集光も必要なシーンでは注意。

`-SpectralBands` は 460・545・610 nm を中心とする幅 45 nm の窓から各 1 波長を取り、カメラサンプルごとに 3 経路を共通乱数で追う。既存の屈折率を d 線の値と見なし、[波長サンプリング](https://doi.org/10.1111/cgf.12419)の考え方を使った分散の試作。Cauchy の 2 項式を F・C 線の差と共通のアッベ数（既定 55）で決める。発光・反射率は RGB のままで、測色用の分光積分や材料ごとの実測分散、分光フォトンは未対応。分割履歴や ReSTIR とは併用しない。

両モードは `-CausticPartition` を含む。不透明面で直接照明を扱った後、透過のみが 4 面まで続いたときは環境の太陽円盤を再加算しない。反射とカメラから直接見える円盤は残す。既存のフォトン方式でもこの分離だけを指定できる。探索で見逃した経路も除かれる近似であり、輝度の低下にも注意する。

### 微小な光沢と間接光キャッシュ

`-Glints` は一次交点の金属とクリアコートに適用。GGX の射影分布を傾斜の累積確率と方位角に写し、世界座標で固定したセルごとにランダムな方位へ周期的なテント関数を置く。方位平均は 1。隣接セルと傾斜リングを補間し、画素の投影幅がセルを超えると通常分布に近づける。既定の 3 mm は観察用の値。legacy BSDF の評価だけを変え、提案 PDF は維持する。[有限個の微小面を扱う研究](https://cg.cs.uni-bonn.de/backend/v1/files/publications/kneiphof_2025d.pdf) と異なり実粒子数や二項分布を再現しない。投影軸の継ぎ目、移動物体の模様の滑り、低解像度で効果が弱くなる点に注意。

`-NeuralCache` は [Real-time Neural Radiance Caching](https://research.nvidia.com/publication/2021-06_real-time-neural-radiance-caching-path-tracing/) の経路打ち切りを、静的シーンの事前学習で試す。1 spp、同一シードの位置・法線・アルベド・残りの放射輝度を 4 パスで取得。2 回目の面で発光までを除き throughput で割った値を教師にする。位置、法線、アルベドから 9→32→3 の ReLU ネットを NumPy と Adam で学習。学習データの 99.5 パーセンタイルで目標を制限する。JSON の数値とシーンの SHA-256 を検査し、HLSL に展開して GPU 上で推論する。シーン外部のテクスチャや照明設定が変わったら再学習する。

粗さ 0.35 以上の拡散主体の二次交点でのみ打ち切り、一次照明と発光は維持。視線依存、学習範囲外、移動物体は不得手。オンライン更新や残差の不偏補正はない。環境照明の 64,853 件で、学習に含めなかった 10% の単一経路 RMSE は定数推定 0.724、ネット 0.716。これは完成画像の誤差とは別の指標。

## 比較手順と実測

デノイズなしの固定カメラ。各方式を 1、2、4、8、16 spp で計測。描画シードは 317、参照は 631。GPU 時間は frame_gpu.csv の先頭フレームを外した total_ms の中央値で、学習・保存・シェーダーコンパイルを含まない。小画像の短い試行ではクロックと初期化の影響が大きい。4K での所要時間には換算できない。

### 環境照明、160 × 90、8 枚、4 spp

参照は通常方式の 128 spp × 8 枚平均。誤差は線形 RGB の全画素と全フレームでの RMSE。時間変動は隣接フレーム差の RMS。平均像誤差は 8 枚の平均と参照との差。静止シーンに限定する。

| 手法 | RGB 誤差 | 時間変動 | 平均像誤差 | GPU ms |
|---|---:|---:|---:|---:|
| 基準 | 0.4212 | 0.6015 | 0.1399 | 0.978 |
| TemporalZ | 0.4017 | 0.5777 | 0.1354 | 0.733 |
| RestirPT | 0.3793 | 0.5317 | 0.1270 | 1.659 |
| PtMutation | 0.3870 | 0.5477 | 0.1275 | 3.348 |
| TemporalZ + RestirPT | 0.3659 | 0.5175 | 0.1254 | 1.504 |
| TemporalZ + PtExpected | 0.3642 | 0.5161 | 0.1242 | 2.632 |
| NeuralCache | 0.3778 | 0.5374 | 0.1260 | 0.592 |
| TemporalZ + NeuralCache | 0.3672 | 0.5302 | 0.1249 | 1.261 |

現状では固定シーンで速度を重視するならキャッシュ、事前学習を避けて低ノイズを狙うなら TemporalZ + RestirPT から試す。PtMutation 単独の追加は 4 spp で悪化。TemporalZ 単独も 1 spp では 1 枚の RMSE が 0.882 から 0.897 へ増え、8 枚平均の誤差は 0.293 から 0.285 へ下がった。単一シードの観察である。

### 集光・塗装・再現性

ガラス球は 128 × 72、4 枚。SunManifold + SpectralBands 同士で太陽円盤の分離前後を比べると、1 spp の最大 RGB 成分は 6579.92 → 17.52、フレーム差 RMS は 32.29 → 1.00、全成分平均は 8.181 → 8.122。4 spp の最大成分も 1651.12 → 12.07。画像をクランプした結果ではないが、集光解を取り逃したときの光量損失もあり得る。参照も分離後の同じ 2 手法の 128 spp × 4 枚平均なので、別モデルの物理的正確さは判定できない。

分離だけを有効にした比較でも、8 spp の通常方式に対し最大成分 2351.78 → 25.53、フレーム差 RMS 19.97 → 0.65、全成分平均 8.839 → 8.776 となった。少数の明るい点に左右される数値で、他シーンや異なるシードへの一般化は未確認。

塗装は 160 × 90、4 枚で Glints の 128 spp × 4 枚を参照とした。4 spp の平均は通常 0.22136、Glints 0.22136。フレーム差 RMS は 0.4388 → 0.4370 で、目立ったノイズ低減は確認できない。見た目の変化を意図したオプションで、実写との一致は未検証。

5K（5120 × 2880）で environment_lights を 7～28 フレーム、4 spp、シード 317、HALF、ExrNoPresent、VerifyExrCopy、GpuTiming で再描画。ProductTile が 0 と 16 の各条件で 2 回ずつ、44 組がファイルの SHA-256 まで一致した。全 88 枚で同一描画の二重読み戻しと保存後の照合も通過。以前の不一致は再現せず、原因は未確定。記録は [repeat5k](../captures/quality-study/repeat5k) にある。

### 再計測コマンド

新規出力先を指定する。比較ページは最後に渡した試行の参照を全方式に共通で使う。同じ名前のケースは後の試行で上書きする。入力条件と参照モデルを揃えること。

```powershell
$sh = (Get-Process -Id $PID).Path
$d = "$env:TEMP/quality-experiment"
python tools/quality_study.py "$d/sampling" --shell $sh
python tools/quality_study.py "$d/expected" --shell $sh --cases PtExpected TemporalZ+PtExpected
python tools/quality_study.py "$d/neural" --shell $sh --cache "$env:TEMP/cache-training/cache.json" --cases NeuralCache TemporalZ+NeuralCache TemporalZ+RestirPT
python tools/quality_viewer.py "$d/lighting" "$d/sampling" "$d/neural" "$d/expected" --label base
python tools/quality_study.py "$d/glass" --shell $sh --scene caustic_ref --width 128 --height 72 --frames 4 --reference SunManifold+SpectralBands --cases base CausticPartition SunManifold SpectralBands SunManifold+SpectralBands
python tools/quality_viewer.py "$d/glass-report" "$d/glass" --label SunManifold+SpectralBands --gain 0.12
python tools/quality_study.py "$d/flakes" --shell $sh --scene layered_sweep --frames 4 --reference Glints --cases base Glints
python tools/quality_viewer.py "$d/paint-report" "$d/flakes" --label Glints --gain 2
```

## 移動カメラとシャッター

[4K の比較ページ](../captures/quality-study/motion/uhd/index.html)・[12 枚の小解像度比較](../captures/quality-study/motion/preview/index.html)・[4K の測定表](../captures/quality-study/motion/uhd/comparison.csv)

`-CameraShutter` は EXR モードと scene の camera.velocity を使う。既定は従来のフレーム中央固定。画素ごとに露光区間をサンプル数で等分し、最初のサンプルを PT 再生に使うときの時間偏りを避けるため、開始区間を画素と絶対フレームで回す。カメラ本体と合焦面は同じ量だけ平行移動するので、薄レンズ光線の始点だけをずらす。動く表面にも同じ時刻を渡す。回転、ピント送り、ローリングシャッターは対象外。モーションガイドはフレーム中心、フォトンは露光区間共通の格子を使う。

```powershell
./tools/render_sequence.ps1 -Scene budget_parallax -Width 3840 -Height 2160 -Samples 8 -Frames 5 -Exr -CameraShutter -ExrNoPresent -NoDenoise -FramesOnly -GpuTiming -OutDir "$env:TEMP/moving-8"
./tools/benchmark_motion_quality.ps1 -Root "$env:TEMP/motion-benchmark" -Uhd
```

ベンチマークは新規フォルダーを使い、384×216 を 12 枚、-Uhd 指定時は追加で 3840×2160 を 5 枚出力。24 fps、180 度、速度 1.8 m/s の平行移動で 1 回の露光幅は 3.75 cm。通常描画のシードは 317。各時刻に移動露光の参照 A、B をシード 631、1297 で別々に計算し、4K では各 32 spp、小解像度では各 128 spp。デノイズ前の線形 RGB で評価する。ページは最大幅 480 px のプレビューで、数値は元の解像度から算出。絶対誤差表示は画素ごとに絶対値を取って縮小し、表示倍率を 4 倍にする。

画像 X から同時刻の参照平均を引いた誤差 E を作り、隣接時刻の E の差の RMS を時間指標とする。これにより参照にもある被写体の見かけの動きを取り除く。物体に沿う再投影誤差ではない。補正後の時間 MSE は、この二乗平均から (A−B)/2 の時間差の二乗平均を引く。参照が独立かつ不偏なら期待値から参照ノイズ分が消える。有限標本では負の値も残す。露光中央固定の行には、意図的なブラーの有無による差も含まれる。

| 4K の設定 | RGB RMSE | 誤差のフレーム差 RMS | GPU ms |
|---|---:|---:|---:|
| 中央固定 4 spp | 0.1339 | 0.1895 | 47.43 |
| 移動露光 4 spp | 0.1063 | 0.1503 | 48.72 |
| 移動露光 + TemporalZ 4 spp | 0.1062 | 0.1503 | 50.03 |
| 上記 + RestirPT 4 spp | 0.1003 | 0.1417 | 109.92 |
| 上記で PtNeighbors 0 | 0.1010 | 0.1428 | 87.42 |
| 移動露光 8 spp | 0.0751 | 0.1061 | 93.88 |

GPU は 150 ms のウォームアップ指定で、先頭を除く 4 枚の中央値。EXR 保存時間は含まない。今回の短い試行では、追加の再追跡より移動露光の本数を増やした方が良かった。シーンごとの再評価が必要。

## 回転・ズーム・ピント送りのあるショット

[12 枚の動き](../captures/quality-study/lens/preview/index.html)・[4K 全景](../captures/quality-study/lens/uhd/index.html)・[4K の中央付近を 480 × 320 で確認](../captures/quality-study/lens/detail/index.html)・[全画素の数値](../captures/quality-study/lens/uhd/comparison.csv)

[実験シーン](../scenes/lens_pull.json) の camera.move は start と duration を秒で指定する。開始前は初期状態、終了後は最終状態。区間内では正規化時間 u を u²(3−2u) で補間する。rotationDeg は世界座標の回転ベクトルで、向きが回転軸、長さが角度（度）。カメラの視線と上方向を同じ軸で回す。focalLengthMm、focusDistance（m）、fNumber は終了値で、省略時は初期値を維持する。ピントは逆距離で補間する。camera.velocity はこの区間の外でも等速で有効。時刻は連番の絶対フレーム番号と fps から求める。

`-CameraShutter` を有効にするとサンプル時刻で薄レンズ光線とレイコーンを更新する。中心固定の比較でもフレーム間のカメラ移動は残す。再投影は現在と前のフレーム中心を使用。F 値の変化は開口径に反映し、線形 EXR の明るさは固定する。実レンズのフォーカスブリージングや絞り羽根、ローリングシャッターは含まない。

### 4K 計測とショットごとの方式選択

24 fps の 4～8 フレームで、ズーム 38 → 56 mm、合焦 2.4 → 5.5 m、F2 → F3.5、回転と平行移動を同時に設定した。参照は移動露光で独立シード各 32 spp。表の GPU 時間は先頭を除いた 4 枚の中央値で、シェーダー準備・保存・デノイズ時間を含まない。

| 方式 | RGB RMSE | 誤差のフレーム差 RMS | GPU ms |
|---|---:|---:|---:|
| 中央固定 4 spp | 0.1528 | 0.2158 | 50.36 |
| 移動露光 4 spp | 0.1292 | 0.1822 | 51.57 |
| 移動露光 + TemporalZ 4 spp | 0.1291 | 0.1822 | 52.68 |
| 上記 + ReSTIR PT | 0.1235 | 0.1740 | 108.92 |
| 上記で PtNeighbors 0 | 0.1245 | 0.1756 | 91.57 |
| 移動露光 8 spp | 0.0916 | 0.1293 | 98.43 |

```powershell
# 新しいプロファイルを作る場合。4K 計測を省く場合は -Uhd を外す
./tools/benchmark_motion_quality.ps1 -Root "$env:TEMP/lens-bench" -Scene lens_pull -Uhd -UhdStart 4
python tools/motion_study.py "$env:TEMP/lens-bench/uhd" "$env:TEMP/lens-detail" --crop 1760 900 480 320

# 既存の計測結果から方式を選ぶ。--output を省くと選択結果だけを表示する
python tools/render_profiled_motion.py captures/quality-study/lens/uhd scenes/lens_pull.json --budget-ms 100 --shell (Get-Process -Id $PID).Path --start 0 --frames 12 --output "$env:TEMP/lens-export"
```

新しく測った場合は第 1 引数に計測先の report/uhd または report/preview を使う。移動露光の候補のうち GPU 中央値が予算以下で、RGB RMSE² + 0.5 × 誤差のフレーム差 RMS² が最小の設定を採用。差分の分散が独立同分散なら元の 2 倍になることを目安にした係数で、知覚モデルではない。全候補が超過したときは最速を採用し overBudget を true とする。シーン JSON、記録された主要シェーダーと生成ツールのハッシュを検査。GPU、外部アセット、ドライバーやショット区間を変更した場合は再計測を推奨する。途中で方式を切り替えず、選択を selection.json に保存する。指定時間内での完了は保証しない。

384 × 216 の tzpt は初回計測と再描画で先頭フレームの最大成分差が約 1.2 × 10⁻⁷、12 枚目の RGB RMSE が 0.0598。再描画 3 回同士の復号画素は全枚一致した。初回との差の原因は未確定。GPU クロックや初期化の影響があるため、僅差の順位は短い 1 試行で固定しないこと。

## レンズ収差と瞳のテスト

```powershell
./tools/render_sequence.ps1 -Scene lens_bokeh -CameraShutter -LensEffects all -PupilQmc -Width 512 -Height 288 -Samples 128 -Frames 12 -Exr -FramesOnly -NoDenoise -GpuTiming -OutDir "$env:TEMP/lens-example"
$study = Join-Path $env:TEMP ("lens-" + [guid]::NewGuid())
./tools/benchmark_lens_optics.ps1 -Root $study
python tools/lens_study.py $study captures/quality-study/optics
```

既定は off。全効果は all、個別指定は -LensEffects 'iris,barrel,breathing,aberrations' のように引用する。-PupilQmc は瞳の乱数だけをフレーム・画素別にデジタルシフトした Sobol 点に置換する。設定例は scenes/lens_bokeh.json の camera.lens、既定値と範囲は tools/lens_profile.py を参照。

- iris は blades 枚の正多角形。rotationDeg は頂点の回転角。外接円の直径は公称焦点距離 / F値。形状による露出差は正規化する。
- barrel は barrelDistanceMm 離れた半径 barrelRadiusMm の仮想開口を投影し、通過する半径の二乗区間幅を寄与に掛ける。周辺の光量低下は残す。
- aberrations は瞳座標と像高を referenceRadiusMm、referenceFieldMm で割り、球面収差 spherical、コマ coma、非点 astigmatism、像面湾曲 fieldCurvature を光線の傾きに加える。係数は mrad。distortion は画面隅を半径 1 とする無次元の放射方向歪み。再投影では逆関数を反復計算する。
- chromatic は axialColor と lateralColor（mrad）で軸上・倍率色収差を近似。RGB 各経路で同じ瞳標本を使い、補助情報には緑の光線を使う。
- breathing は合焦距離 D と焦点距離 f を同じ単位にして 1/(1−breathing × f/D) 倍に投影距離を変更する。F値も同倍率にして瞳径を維持。0 は固定、1 は薄レンズの繰り出し相当。

レンズ処方の逐面追跡、回折、自然周辺減光は含まない。係数は実験用。インライン経路専用で GI 再接続や NRC 学習には未対応。色収差は経路誘導、ReSTIR DI/PT、反射透過の履歴分離、AdaptiveProduct と併用不可。
参考 [PBRT の多面レンズモデル](https://pbr-book.org/3ed-2018/Camera_Models/Realistic_Cameras) と [Seidel 収差](https://ansyshelp.ansys.com/public/Views/Secured/Zemax/v261/en/OpticStudio_User_Guide/OpticStudio_Help/topics/Seidel_Coefficients.html)。

512×288、128 spp、24 fps、12 枚の点光源テストで先頭を除いた GPU 中央値は薄レンズ 37.75 ms、色収差以外 37.11 ms、全効果 116.18 ms。単一試行で小差に有意性はない。比較 CSV は線形 EXR の max(G−0.04,0) を中央と左端の領域で積算し、上段の中心から左右一つ目の重心間距離も記録する。先頭の左端は口径食のみで 2652 → 1763、中央は 2538 → 2544。ブリージングのみで先頭から末尾に 237.68 → 222.55 px。閾値付き指標のため絶対測光には使えない。

## 4面の参照光線と高速色収差

```powershell
$study = Join-Path $env:TEMP ("compound-" + [guid]::NewGuid())
./tools/benchmark_compound.ps1 -Root $study
```

生成物は compound.json、fit.json、report/compound/index.html、report/pull/index.html。CPU 校正だけなら python tools/compound_lens.py $study を実行する。生成したシーンは -Scene "$study/compound.json" -LensEffects 'aberrations,chromatic' で使う。従来のモデルはそのまま残す。

tools/compound_lens.py は合成した両凸2枚をセンサーから追い、球面交差とスネルの法則を各面で評価する。緑の近軸光が 3.5 m に合焦するよう空気間隔を決定し、前面頂点平面の瞳位置から逆算して各色の出射傾きを取得する。瞳半径 12 mm、像高 25 mm まで。固定焦点で、カタログガラス、回折、面反射、瞳面の放射測定補正は扱わない。再投影は公称投影を使う。ピント送りの比較は従来のレンズを使用する。

正規化瞳 p と像高 h について p·p、p·h、h·h を変数にした二次多項式二つで p と h を線形結合し、各色の傾きを直接出す。4096 組で最小二乗、別の 8192 組で検証。各色独立に再推定した3次式から5次式に替えると傾きの RMS × 1000 が 0.22510 → 0.01148、赤青の傾き差の RMS × 1000 が 0.01669 → 0.00097。CPU の単精度基底評価と倍精度参照との差であり、既存プリセットの画像誤差や GPU の演算誤差を示す数値ではない。

-FastChromatic は色収差を含む偶数固定 spp の EXR 用。緑は全標本、赤青は組ごとに順を無作為化し各半数で寄与を倍にする。-PupilQmc 併用時は赤青の瞳を組番号で引く。単純間引きでの 32 spp の線形 RGB RMSE は4面 0.827、ピント送り 0.634 だった。組番号で引くと 0.723、0.506 に改善した。

512×288、デノイズなし、4面8枚、ピント送り12枚。GPU 時間は先頭を除く中央値、RMSE は別シードの同じ GPU モデルの通常版 128 spp を基準に全画素・全フレームで集計した。基準にも標本誤差が残る。

| シーン | 通常32 spp (ms / RMSE) | 高速32 spp | 高速48 spp |
|---|---|---|---|
| 4面 | 29.00 / 0.503 | 20.95 / 0.723 | 28.81 / 0.565 |
| ピント送り | 30.81 / 0.355 | 21.25 / 0.506 | 29.66 / 0.400 |

高速48 spp は通常32 spp と同じ一次光線数でも RGB 誤差が大きい。色縁を重視する最終出力には通常版を推奨する。

## AC254-100-A のピント送り

```powershell
$study = Join-Path $env:TEMP ("focus-" + [guid]::NewGuid())
./tools/benchmark_focus.ps1 -Root $study
```

report/index.html で比較できる。CPU 校正は python tools/focus_lens.py $study だけでよい。生成した focus.json の camera.lens を使い、-LensEffects 'aberrations,chromatic' -CameraShutter -PupilQmc を指定する。-FastChromatic は任意。比較用 frozen.json では全色の一次項を同じに保ち、高次項だけ無限遠に固定した。

[Thorlabs ESK50-A カタログ p.5](https://www.thorlabs.com/catalogpages/obsolete/2020/ESK50-A.pdf#page=5) の物体側からの曲率半径 62.75、−45.71、−128.23 mm、中心厚 4、2.5 mm をセンサー側から逆に追跡する。硝材は SCHOTT [N-BK7](https://media.schott.com/api/public/content/5a407c766ca04bb19392e41efdcbd549?v=6a265694#page=1) と [SF5](https://us.shop.schott.com/advanced-optics/en/Optical-Glass/SF5/c/glass-SF5)。C、d、F 線を RGB の代表にした。d 線の近軸計算で有効焦点距離 100.070 mm、後側焦点距離 97.164 mm。公称値は 100、97.1 mm。

レンズは接合2枚3面。前面頂点面をカメラ原点とし、合焦距離はここから測る。センサーとの間隔を変える全群繰り出し相当の仮想カメラで、レンズのワールド位置は固定。公称100 mm、仮想絞り半径8 mm以下、像高20 mm以下、合焦距離0.5 m以上。製品固有の鏡筒やコーティング、製造誤差、回折、反射は未評価。線形の画角は緑の係数に連動し、前フレームにも同じ処理を適用する。再投影は高次収差を含まない。

無限遠・1 m・0.5 m で各4096組を校正。RGB別5次式の各係数を逆距離の二次式で補間する。シャッター内の標本時刻ごとに評価。別の8距離×4096組の瞳・像高について、倍精度の逐面追跡に対する単精度近似の傾きのRMS誤差は固定版 3.831e−4、距離連動版 2.356e−7。赤青の傾き差のRMS誤差は 2.171e−6 → 2.237e−8。CPU での近似検証であり、実写やGPU出力画像の誤差ではない。spots.svg は像高16 mmのd線を物体側の合焦面で比較する。環状の点配置は瞳の標本位置を表し、明るさの分布ではない。

512×288、64 spp、12 枚、デノイズなし。先頭を除く GPU 時間中央値は固定版 63.49 ms、距離連動版 63.65 ms、高速色収差併用 42.39 ms。単一試行の小差から性能差は断定できない。

## ダブルガウス型とゾナー型の逐面追跡

```powershell
$study = Join-Path $env:TEMP ("photo-" + [guid]::NewGuid())
./tools/benchmark_photo.ps1 -Root $study
```

report/index.html と report/night.html は同じ条件で2処方を比較する。spots.svg を同じ場所に置くこと。元のシーン JSON は $study 直下に残る。既存カメラへの適用は camera.lens を {"prescription":"gauss"} または {"prescription":"sonnar"} に置き換え、-LensEffects 'aberrations,chromatic' -PupilQmc で描画する。aberrations 単独では各処方の基準波長で全色を追う。all はこの処方では色収差を含む逐面追跡。絞り形状は内部の円形絞り。固定50 mm、F2〜8、画面対角32 mm以下、前面頂点から0.5 m以上。全群繰り出し相当でセンサー間隔を変える。-CameraShutter で露光内の時刻にも対応する。-FastChromatic は偶数固定 spp の EXR 用。

### 処方と仮定

- [Mandler US3291553 表](https://patentimages.storage.googleapis.com/10/3c/b7/7724b788fd6e5d/US3291553.pdf#page=2) は4群7枚12面。単位焦点距離に対する逆半径 ρ を 50/ρ mm に変換し、厚さを50倍した。e線と対応するアッベ数を使用。
- [Bertele US1998704 実施例 I](https://patentimages.storage.googleapis.com/11/4a/f0/bb2cacc90d3aab/US1998704.pdf#page=2) は3群6枚9面。100 mm 処方を半分に縮小。表の D 線とアッベ数を使用。
- どちらも空気中の近軸行列からセンサー間隔、画角、絞り倍率、射出瞳位置を求める。計算した有効焦点距離は順に 50.007、50.015 mm。絞りは仮に物体側から第6面と第7面の中間。F値による入射瞳径を前群で内部絞り径に変換する。ガラスの波長依存性は二項 Cauchy 式で補間し赤656.3 nm、緑はそれぞれの基準線、青486.1 nm。市販個体の実測ではない。
- センサーから射出瞳の周囲に一様面積で標本を置き、各球面、接合部、絞りを通す。実際の絞りで遮られた光線にはゼロを返す。近軸瞳面積を基準に候補面積比と cos⁴ を掛ける相対露光。機械的な鏡筒と各面の有効径、コーティング、反射ゴースト、回折は未評価。提案円は像高に合わせた近似で、外側の通過光線の有無は離散的な条件で検査する。
- 光線図はセンサー上の一点から逆に追った物体側の分布。図は等間隔の環、数値は別の等面積標本32768本の緑の重み付き重心とRMS半径。F2・0.65 mで像高0、8、14 mmの順にダブルガウス型は0.331、0.453、0.634 mm、ゾナー型は0.546、0.412、0.648 mm。像面での解像力やMTFを直接表す数値ではない。
- 512×288、128 spp、12枚ずつ、デノイズなし。先頭を除くGPU中央値はダブルガウス型とゾナー型の順に目盛りで125.25、124.87 ms、らせんで408.93、407.70 ms。シーン全体の時間でレンズ単体のコストは分離していない。

## 写真レンズの反射、単層膜と逆光テスト

```powershell
$study = Join-Path $env:TEMP ("flare-" + [guid]::NewGuid())
./tools/benchmark_flare.ps1 -Root $study
```

report/index.html で2処方×5条件を比較する。各条件の mean.exr は線形平均、stray.exr は同じ膜の直達光に (1−veil) を掛けて引いた差分。動くシーンのフレームをこのツールで平均しないこと。通常のシーンでは camera.lens に次の例を指定し、-LensEffects all -PupilQmc を使う。

```json
{"prescription":"gauss","coating":"single","ghosts":true,"veil":0.006,"straySamples":4}
```

- gauss と sonnar に対応する。追加設定を全て省略すると従来の透過モデル。coating を bare または single にすると面ごとの無偏光フレネル反射と透過損失を計算する。色収差を有効にすること。空気に接する面にだけ屈折率1.38、設計波長550 nm、膜厚約99.64 nmの無吸収単層膜を仮定。膜内では s/p の振幅を干渉させ、面間では強度を乗算する。[薄膜の参考資料](https://ntrs.nasa.gov/api/citations/19870012868/downloads/19870012868.pdf#page=163)
- ghosts は2回反射する面の組を緑の垂直入射反射率の積で重点抽選する。下限は各面0.002。実際の寄与は角度、波長、膜、再通過した絞りと面を考慮し抽選確率で割る。逆走中は法線と媒質比を反転する。軸方向の符号が合わない経路を棄却する。候補円は近軸射出瞳半径の2倍で、外側を通る迷光が欠ける可能性がある。4回以上、センサー反射、偏光履歴、鏡筒反射は含まない。
- veil は0〜0.1の前面散乱近似。指定割合を直進成分から取り、傾きの標準偏差0.085のガウス分布で別のシーン光線を追う。反射光の再散乱は省略。膜と散乱の値は比較用で、市販レンズ固有の測定値ではない。
- straySamples は1〜16、既定1。ghosts か veil が有効なときだけ指定する。併用時は迷光候補の25%を散乱へ配分する。通常経路は毎回残し、補助情報には直達の緑を使う。低spp・小さい光源では迷光に粒が残る。-FastChromatic と -CameraShutter は併用可能。

384×216、F2.8、128 spp、静止16枚の平均、迷光4標本。両処方の無コート直達画像で RGB 最大値がともに2未満の共通領域に対して、フィルタ前の差分の線形輝度を平均した。無コートから単層膜でダブルガウス型 0.99184 → 0.12906、ゾナー型 0.28256 → 0.11886。GPU時間は最初のフレームを除く中央値で、順に105.08 → 120.19 ms、91.73 → 102.69 ms。無コート直達のみは16.69、15.55 ms。比較ページだけは既定で差分にσ1.6 pxのガウスフィルタをかけ、切り替えられる。EXRには適用しない。

## 小さな発光球からの二回反射ゴースト

```powershell
$study = Join-Path $env:TEMP ("forward-ghost-" + [guid]::NewGuid())
./tools/benchmark_forward_ghost.ps1 -Root $study
```

report/index.html と report/sonnar.html では先頭12枚と全枚平均を選択できる。通常の描画では camera.lens に prescription、ghosts=true、coating を指定し、-Exr -LensEffects all -ForwardGhostRays 8 を追加する。0 なら従来のセンサー側。1〜128 は画素数に掛ける光源側標本数。RGB は同じ発光球、前面位置、光線方向、反射面の組を共有する。-FastChromatic は通常のカメラ経路側に作用。-ForwardGhostOnly -NoDenoise で光源側ゴースト層だけを線形 EXR にする。合成時にこの層を二重に加えないこと。

既存 DX12 フォトンパスの出力面に浮動小数点 CAS で加算し、UAV バリア後に通常画像と合成する。-GhostFilterRadius 1〜5 で迷光層だけに三角カーネルを適用。未使用のコースティクス用領域を作業用にするため全体クリアが増え、上限は16121856画素。既定は平滑化なし。半径3では7×7画素の範囲を使うため鋭い輪郭も少し軟らかくなる。

### 推定範囲

- 不透明シーン、固定 spp、DX12 EXR、通常のインライン描画用。光源側を選ぶとセンサー側の二回反射を置換する。直達像と veil はカメラ側に残る。発光球に直接つながるゴーストだけが対象で、メッシュ、環境、間接光、透過物越しのゴーストには対応しない。これらが重要なときは従来方式を使う。
- 半径20 mmの前面接平面上で発光球を輝度と投影面積の近似で選び、見込み立体角内を一様抽選。遮蔽を確認し、空気から入射した光線を各面で屈折・反射させ、センサー上の到達画素に加算する。立体角は x=(r/d)² として 2πx/(1+√(1−x))。選択確率と面の組の確率を補正し、物体側の余弦と面積、画素面積、近軸射出瞳立体角からカメラ経路と同じ露出基準に変換する。前面の範囲と近軸射出瞳半径の2倍の制限は近似。浮動小数点の加算順は固定しない。
- 256×144、64 spp、無コート F2.8、静止64枚。半径18 mm、約6 m先、発光強度180000の球。画素座標(213,40)から半径12 px以内を除外し、各画素の線形輝度の不偏時間分散を空間平均して平方根を取った。GPU 時間はクロック変動を避けるため後半32枚の total_ms 中央値。直達のみと遮蔽の2枚は画質確認用。別シードの光源側96標本×24枚は同一方式内の収束比較用で、独立な物理参照ではない。

| レンズ | センサー側 ms / 時間RMS | 光源側8 ms / 時間RMS | 光源側8＋半径3 ms / 時間RMS |
|---|---|---|---|
| ダブルガウス型 | 6.60 / 25.003 | 2.76 / 1.006 | 3.09 / 0.199 |
| ゾナー型 | 5.40 / 7.359 | 2.33 / 0.296 | 2.90 / 0.057 |

光源側8標本と96標本の領域平均輝度は順に0.91732と0.91772、0.28577と0.28626。遮蔽時のゴースト単独出力は両処方で全画素ゼロ。固定予算でも小さな発光球がないシーンや広い光源で同じ効果は保証されない。

## 発光メッシュ・HDR環境とゴースト専用の時間平均

```powershell
cmake --build build --config Release
$study = Join-Path $env:TEMP ("ghost-sources-" + [guid]::NewGuid())
./tools/benchmark_ghost_sources.ps1 -Root $study
```

report/index.html で発光メッシュ、HDR環境、混合、カメラ移動を比較する。通常の出力には、写真レンズで ghosts=true とし、-Exr -LensEffects all -ForwardGhostRays 12 -GhostFilterRadius 2 -GhostTemporal 16 を指定する。-ForwardGhostOnly -NoDenoise を追加するとゴースト層だけを取り出せる。C++側にGPU専用履歴領域を追加したので更新前のバイナリは使わないこと。

- 発光球、発光三角形、HDR環境のうち有効な種類を等確率で選び、選択確率を補正する。発光三角形には面積・輝度と発光テクスチャの分布を使い、面積密度を立体角密度に変換する。緯度経度HDRは行と列のCDFで選び、セル内を立体角一様に抽選。メッシュは最前面の三角形IDが一致する場合、環境は遮蔽物がない場合だけ採用する。前節の発光球のみという制約は解消。解析的な太陽や点光源、間接光、ガラス越しの発光体は対象外。
- -GhostTemporal 0 は既定の無効。2〜64 は実効履歴の上限。空間フィルタ後、直達像と合成する前に同じセンサー画素のRGBと重みを更新する。静止時は上限まで算術平均し、以後は現在の重みを上限の逆数とした指数平均。1画素16バイト、3840×2160で約126.6 MiBのGPUメモリを使い、履歴のCPU転送はない。連番開始時はリセットする。カメラの位置・回転・投影距離・合焦距離から移動量を見積もり、変化時は色の差も使い信頼度を下げる。推定2画素以上で履歴を破棄。光路ごとの再投影ではないため、静止カメラで遮蔽物だけ動く場合などに残像の可能性がある。
- テストは256×144、24 fps、32枚、ゴースト用12標本、空間半径2、ゴースト層だけの線形RGB。後半16枚の隣接差RMSは発光メッシュ0.20415 → 0.00926、HDR環境0.22724 → 0.01027、混合0.42927 → 0.01943。静止時のちらつきの指標で、参照画像からの誤差とは区別する。混合の平均と各光源の平均の和は各色0.1%以内で一致。急なパン中の3枚は履歴なしとの差がRMS約1.04e−8、完全遮蔽では全画素ゼロ。GPU時間は混合で2.21 → 4.11 ms。短い連番間でGPU時間の変動が大きく、差分はデノイズ単体の所要時間ではない。

## 反射面の組ごとのゴースト再投影

連番の光源側追跡に `-LensEffects all -PupilQmc -ForwardGhostRays 24 -GhostFilterRadius 2 -GhostTemporal 12 -GhostPairMotion` を指定する。比較用のゴースト層だけを出すには `-ForwardGhostOnly -NoDenoise -Exr` も指定する。球と箱のシーン定義では `"velocity":[1.25,0,0]` で毎秒の並進量をメートルで指定できる。発光メッシュは静止形状、環境は固定方向を仮定する。

同一の瞳位置、反射面の組、色成分で前時刻のセンサー座標を求める。前時刻の可視性、変位の分散、RGBの変化で履歴を弱める。現在の寄与がない組はゼロに戻すため、極端に少ない標本では取りこぼしでも暗くなる。同じ組に重なる光源は変位が混ざる。

再現には未使用の出力先で `./tools/benchmark_ghost_motion.ps1 -Root "$env:TEMP/ghost-motion-study"` を実行する。report/index.html と sonnar.html で4条件を切り替えられる。発光球と遮蔽板が交差する192×108、24 fps、25枚のゴースト層を比較した。基準は異なる乱数系列の128レイ、履歴なし。表は線形RGBの全フレームRMS誤差と、初回を除くGPU時間の中央値。時間は単回の測定で変動を含む。

|レンズ|履歴なし|同一画素|組別再投影|同一画素 → 組別のGPU時間|
|---|---:|---:|---:|---:|
|ダブルガウス型|0.1959|0.8000|0.1755|7.27 → 8.37 ms|
|ゾナー型|0.0582|0.2320|0.0509|5.06 → 5.43 ms|

12〜14枚目の完全遮蔽時の最大成分はそれぞれ3.258、1.375から両方ゼロ。15〜17枚目のRMS誤差は0.9940 → 0.1742、0.2933 → 0.0516。比較用の高標本画像にも標本誤差は残る。

履歴は組ごとにRGBと重みを単精度で2面保持する。上記では66組で41.8 MiB、36組で22.8 MiB。作業領域に収まるよう縦横を奇数倍の間隔で間引く。run.json の ghostPairScale と ghostHistoryCells で間隔と履歴の総要素数を確認できる。512×288の混合光源では間隔3で3枚の有限値出力を確認した。高解像度では小さな像がぼける可能性があり、4Kでの画質と速度は未検証。

## 同じ反射面に重なる光源と4K向け履歴

上の連番設定に `-GhostSeparateSources -GhostHalfHistory -GhostHistoryMiB 96` を追加する。3項目は独立に指定可能。既定は光源共有、FP32、履歴上限246 MiB。上限はゴーストの履歴2面にのみ適用し、作業用グリッドや出力は別途必要。run.json に ghostSourceGroups、ghostHistoryBytes、ghostPairScale を記録する。

発光球はシーン内の順序、発光三角形は発光材質、HDR環境は全体で1グループ。各グループに反射面の全組を割り当てる。材質を共有する複数の発光メッシュや環境内の複数の明点は分離しない。組数とグループ数の積が4096を超える設定は拒否する。光源を増やすと処理量が増え、一定予算での履歴解像度も下がる。

FP16版は隣接する履歴2件を1個のuint4に格納し、フレームごとに境界を揃える。非負RGBの65504超は負のlog2で保存し、補間前に復号する。変位や現フレームの集計はFP32のまま。暗部の丸めと極端な高輝度での精度低下に注意。

再現には `./tools/benchmark_ghost_overlap.ps1 -Root "$env:TEMP/ghost-crossing" -Test4K` を新しい出力先で実行する。report/index.html で4方式を比較できる。192×108、24 fps、25枚、ダブルガウス型66組、24レイ、履歴上限12。別シードの128レイ履歴なしを基準に線形EXRで測定した。

|履歴|全体RGB RMS誤差|13枚目の青成分RMS誤差|履歴MiB|
|---|---:|---:|---:|
|光源共有|0.3452|0.6917|41.77|
|光源別 FP32|0.3258|0.1542|83.53|
|光源別 FP16|0.3258|0.1541|41.77|

同じ格子での光源別FP16とFP32の相対RMS差は0.092%。赤い球が青い球の手前を通る13枚目の青成分平均は共有0.4903、光源別FP16で0.0367、参照0.0215。参照にも標本誤差がある。

3840×2160では光源別、1レイ、冒頭3枚のゴースト層を出力した。FP32の間隔13で199.13 MiB、FP16の予算96 MiBで間隔15となり74.25 MiB。履歴割り当ては62.7%減った。初回を除く2枚のGPU時間は85.10 msと85.07 ms。速度差の判断や4Kでの交差時の画質評価には追加測定が必要。

メッシュと環境を併用した257×145の試験で一度GPUハングを検出。画面外のレーンの除外と浮動小数点加算のCAS再試行上限（1024回）を導入後に同じ条件で4枚を出力した。原因は未確定。上限到達時はその加算を落とす。

## 4Kの疎なゴースト履歴

既存の光源別設定に `-GhostSparseTiles -GhostHistoryMiB 72 -GpuTiming` を追加する。DX12の固定サンプル、光源側追跡、GhostPairMotion が必要。未指定時の疎な履歴予算は同じ格子で密に保存した容量の75%をMiB単位で切り上げる。容量は予約量であり、現在フレームのRGBと変位を集計する既設グリッドは含まない。

1. 光源と反射面の組ごとに8×8セルのタイルを走査する。フィルタが届く隣接セルも判定に含める。空の層はマスクから除外する。
2. GPU上で有効タイルにページを割り当て、前のページ表から4点を個別に引いて再投影する。履歴セルごとに一度だけ合成する。
3. 合成したRGBを画面へ双線形補間する。従来は出力画素ごとに履歴判定していたため、拡大時の画像は完全一致しない。

通常の同期EXR出力でGpuTimingを有効にすると、frame_gpu.csv の ghost_active_pages と run.json の ghostPageCapacity を比較できる。必要数が上限を超えるとそのフレームの光を合成した上で、超過分の履歴保存を省く。割り当て順は固定されないため、動画では最大必要数を超える予算を推奨する。ストリーミング出力のページ計測は未対応。

再現コマンドは `./tools/benchmark_ghost_tiles.ps1 -Root "$env:TEMP/ghost-tiles-study"`。出力の index.html では比較画像と線形RGBの絶対差10倍を表示する。tiles.json の相対RMS差は各フレームの差分RMSを従来方式のRMSで割った値。

ダブルガウス型66組×移動する6光源、3840×2160、1レイ、FP16、履歴上限12、ゴースト層のみ。5枚中先頭を除いた4枚のGPU時間中央値を比較した。

|方式|格子間隔|追加バッファ|GPU時間|
|---|---:|---:|---:|
|全層|21 px|113.89 MiB|416.56 ms|
|疎なタイルとセル単位の合成|21 px|72.00 MiB|48.53 ms|

履歴格子は両方式とも183×103。72 MiBには対応表と合成用のRGB領域も含む。必要数は62218〜62826ページ、容量72508ページ。全5枚の相対RMS差は1.06〜1.34%、平均値の差は0.50%以内。別試行では全層224.76 ms、48 MiBの疎な方式49.80 msで、後者は47932ページしか確保できず履歴が欠けた。全層の時間には大きな変動があり、短い計測から一定の高速化率は保証できない。タイル省略とセル単位の合成が両方含まれる。

159×89の等倍比較では5枚の相対RMS差が最大6.8×10⁻⁹。意図的に予算1 MiB、60ページに制限した場合も初回の差はゼロで、5枚目には約11.5%に増えた。疎な方式でも全ページを予約すると対応表と端数のぶん全層より容量が増える。

## ゴーストの可変解像度

疎な方式に `-GhostVariableTiles` を追加する。線形輝度の最大値が GhostFinePeak（既定0.15）以上、または輝度の最大最小差が GhostFineContrast（0.075）以上の層は8×8を維持する。周囲のフィルタ範囲も判定に含める。端数のあるタイルも元の格子を維持する。それ以外は2×2ごとにRGBと変位統計をまとめて4×4で履歴判定する。ページ表の最上位ビットに格子の種類を保存する。ページ容量は共通で、別の縮小合成面が必要になる。等輝度の色境界や判定が切り替わるときのちらつきには注意。

再現例（出力先は新しいディレクトリを使用）
```powershell
foreach ($mode in 'fixed','variable') {
  ./tools/render_sequence.ps1 -Scene scenes/ghost_six.json -Width 3840 -Height 2160 -Samples 2 -Frames 5 -Exr -NoDenoise -FramesOnly -GpuTiming -LensEffects all -PupilQmc -ForwardGhostRays 1 -GhostTemporal 12 -GhostPairMotion -GhostFilterRadius 2 -ForwardGhostOnly -GhostSeparateSources -GhostHalfHistory -GhostHistoryMiB 72 -GhostSparseTiles -GhostVariableTiles:($mode -eq 'variable') -OutDir "$env:TEMP/ghost-$mode"
}
python tools/ghost_variable_study.py "$env:TEMP/ghost-fixed" "$env:TEMP/ghost-variable" "$env:TEMP/ghost-report"
```

6光源で5枚の延べ312779タイル中113975枚が縮小対象。固定版を基準にした線形RGBの相対RMS差は全体0.89〜0.95%、固定版の輝度上位5%で0.52〜0.57%、輝度勾配上位5%で0.63〜0.67%。初回を除くGPU時間中央値は同期で24.00→23.32 ms、ExrNoPresentで24.24→24.26 ms。ゴースト層のみの短い試験で速度向上は出力方式に依存する。同期試験で2枚後にフェンス待ちが継続したため、オフラインの疎な同期出力は不要な画面提示を省き、フェンス通知は維持した。変更後に5枚の出力を確認したが、停止の根本原因は未確定。

## 光源側の適応追跡

疎な方式に `-GhostExplore 1` を追加すると瞳を等面積の16×16区画に分け、反射面の組ごとに前フレームで到達した区画を記録する。光源間はこの到達フラグだけを共有する。初回は全候補、以後は未到達の区画を指定値/4の確率で探索し、生存した寄与に逆確率を掛ける。2、3で探索率を上げられる。4と `-GhostStratified` の併用で層化だけの対照になる。指定なしは既存の抽選を維持する。

8×4のスレッド群に瞳と反射面CDFの区画を割り当てる。区画内の位置、光源は各候補で抽選する。4K向けで、低解像度・低レイ数では区画の網羅性が落ちる。急な遮蔽解除では再発見までの遅れや逆確率補正による粒に注意。可変タイルの輝度判定や時間フィルタ後の不偏性は保証しない。

再現は `./tools/benchmark_ghost_sampling.ps1 -Root "$env:TEMP/ghost-sampling"`。4K、移動する6光源、1レイ、5枚、非同期EXR、ゴースト層単体。初回を除くGPU時間中央値は同じ層化で全追跡19.74 ms、探索率1/4で17.96 ms。線形RGBの相対RMS差の最大は全体0.111%未満、輝度上位5%で0.031%未満、勾配上位5%で0.053%未満。非同期ではページカウンタは未計測。同期の別試行では固定17.21 ms、適応162.36 msと逆転し、合成段階も大幅に遅くなった。負荷変動が大きく長尺の高速化率は未確定。

補足比較で別シード8レイの画像に対する各フレームの相対RMS差は従来の独立抽選3.65〜5.85%、適応3.59〜5.70%。8レイ側で履歴予算を超えたため概算に限る。

## 同期EXRの待ち時間と切り分け

`-Exr -SyncMapped -GpuTiming` はDX12のFLOAT出力を1枚の共有領域で渡す。受信側は保存完了後に次の描画を許可する。最終画像も完了通知を返す。従来の同期出力と非同期の ExrNoPresent は別に残した。共有領域を使う場合、RGBA32Fの一時ファイルは不要。4Kで1面なら1枚あたり書き込みと再読込を合計253.125 MiB省く。GPU読み戻しは残る。OpenEXR使用時は ExrThreads（既定8）で1枚の圧縮を並列化し、メモリ上で圧縮を完了してから保存するため、圧縮済み1枚分と並べ替え用の容量が必要。ライブラリがない場合はOpenCVに戻る。

frame_gpu.csv の total_ms は描画のGPU時間。draw_wait_ms は描画後のCPUフェンス待ちで、GPU時間と重複する。readback_ms はコピーの準備と待機、handoff_ms は共有領域または従来の中間ファイルへの書き込み。receiver_wait_ms は共有領域の受信、変換、保存と完了通知を含む。exr_write.csv はメモリ内圧縮に対応したOpenEXRでの圧縮とOSへの書き込みを分離する。物理ディスクの永続化時間ではない。

`./tools/benchmark_sync_exr.ps1 -Root "$env:LOCALAPPDATA/ShaderLabBench/repeat" -Count 12` で比較。GPU時間のみの計測は疎なゴーストの連番指定に `-GhostTimingOnly -ProbeGapMs 700` を追加する。このモードは画像を保存しない。比較用の連続実行は ProbeGapMs を0にする。出力先は未使用のパスを指定する。

4K、移動する6光源、1レイ、72 MiB、可変タイルと適応追跡で検証。描画だけの連続240枚と、毎回完了後に700 ms待った24枚を比較。先頭を除いた同じ23枚の中央値は15.53→77.97 ms、P95は16.00→149.98 ms。待ち自体はGPU時間に含まれない。描画間隔だけで悪化を再現できたが、電力状態やスケジューラの内訳は未確定。

試作段階では共有メモリとOpenCVの24枚、OpenEXR直接保存の64枚を確認。後者のフレーム47では受信待ち52.63秒に対しGPU描画44.53 ms。メモリ内圧縮版32枚では圧縮中央値227 ms、最大247 msに対し、書き込みは約54 msから4.77秒まで変動した。環境負荷と保存先の状態に依存し、各方式の最大時間の単純比較はできない。保存先が追い付かなければ同期方式でも非同期方式でも長期の処理量が制約される。

### まとめて同期保存する場合

`-Exr -SyncBatch 12 -GpuTiming` で有効化する。SyncMapped は自動で有効になる。1〜32枚の指定に対応し、1枚ずつ共有する領域から受信側のRAMへコピーする。指定枚数または最終フレームに達した時点で描画を止め、連番の順に保存する。時間フィルタの処理順序は保つ。4K・RGBA32Fが1面の場合、12枚の退避に約1.48 GiB、さらに共有領域、現像、圧縮用メモリが必要。ガイドが増えるとその分も保持する。run.json の syncBatchBytes は退避するデータだけの容量。保存待ちは各グループ末尾の receiver_wait_ms に集まる。各画像の圧縮と書き込みには exr_write.csv を参照する。

[計測結果](../captures/quality-study/ghost-sync/batch.json) は同じ4K、6光源、FLOAT ZIP、先頭12枚、GPU時間は先頭を除く。従来が46.43秒、12枚同期保存が9.34秒。GPU時間中央値は15.94→15.75 ms、P95は16.46→16.40 ms。最大相対RMS差は1.38×10⁻⁶。1枚ずつ保存完了を待つ場合は64.57秒、GPU時間中央値194.57 ms。保存先の書き込み時間が試行間で大きく変わったため、固定の高速化倍率とはみなせない。

[73枚の連続出力](../captures/quality-study/ghost-sync/batch73.json) は12枚×6回と端数1枚。全体79.93秒。GPU時間中央値15.68 ms、P95は68.13 ms。グループ内部の中央値15.59 msに対し保存直後は68.14 ms。圧縮中央値170 ms、ファイル書き込み中央値55 ms、書き込みP95は3080 ms。長い保存待ちを減らすには空きのある高速な保存先を選ぶ。受信と保存を重ねてもよい場合は既存の ExrNoPresent も比較する。同期保存が必要で、RAMに余裕がなければ SyncBatch を小さくする。
