# 2D MLS-MPM で砂と雪を比較する

[計算済みの比較レポート](../../docs/sand/friction-study.zip)を展開し、friction.html をブラウザーで開く。オフラインで再生できる。まずは 2 秒前後で止め、幅と平均速度を切り替える。CSV は 4 条件 × 720 コマ。

![12 秒後の砂柱の幅と全時間の推移](../../docs/sand/mpm-study.png)

## 条件を一つだけ変える

リポジトリ直下で Python 3.11 以降と WebGPU 対応環境を使う。比較だけなら Windows のアプリのビルドは不要。

```powershell
python -m pip install -r tools/mpm/requirements.txt
python tools/mpm/compare.py --scene column --name friction --sweep friction 0.39 0.55 0.61 0.78
```

乾砂の既定値から指定した項目だけを変え、順に計算する。指定できるのは friction、cohesion、floor、gravity、dome 専用の radius。雪の材料では floor、gravity、radius と mu、lambda、compression、tension を指定できる。シーンは column（既定）、pour、dome、jets。値は 2～4 個。上の例では約 365 MiB の軌道を build/friction-1.mpm から friction-4.mpm に保存する。同名の軌道があれば計算前に停止するため、再実行時は保存名を変える。

## 既存の軌道を比較する

```powershell
python tools/mpm/compare.py friction-1 friction-3 --name pair
```

同じシーンの MPM2 または MPM3 キャッシュを使う。build/pair.html と build/pair.csv を生成し、同名のレポートは更新する。実験室の比較ボタンは comparison.html と comparison.csv を使う。MPM2 にソルバーの版は記録されないので、条件を切り分けるには同じ版で作った軌道を選ぶ。

- 図は 240 × 112 セルの物質点数を 0、1、2、3 以上の 4 段階で示す。奥行き表示や粉塵の影響は含まない。
- 幅は横位置の 99 百分位と 1 百分位の差、高さは床からの 99 百分位。全体の外接寸法とは異なる。平均速度は全物質点の速さの算術平均。注砂中は空中の粒も含む。
- 左右の位置制限から 1.5 セル以内に物質点があれば注意を表示する。接触力の測定ではない。
- 例は 8,192 点、床摩擦 0.8、粘着力 0、重力 0.018、乱数シード 731。12 秒後の幅は順に 225.14、166.81、150.72、117.27 セル。最初の条件は壁の影響を受けうる。実砂の物性値への換算はしていない。

## 実装と検証

シーンと設定は scenes.py、発生と計算の制御は bake.py、格子への転送・応力更新・粒子への転送は砂が sand.wgsl、雪が snow.wgsl にある。[物理モデルと近似](../../REFERENCE.md#2d-mls-mpm-replay)を参照。

## 雪の材料

雪は `--material powder`（新雪）、`packed`（圧雪）、`wet`（湿雪）で選ぶ。雪のソルバーは固定コリオテーション弾性と特異値クランプによる塑性流動を使う。圧縮限界と引張限界を超えた変形を塑性として扱い、雪の塊は崩れながら形を保つ。

```powershell
python tools/mpm/bake.py --scene column --material powder --name snow-column
python tools/mpm/bake.py --scene pour --material packed --name snow-pour
python tools/mpm/check.py snow-column snow-pour
.\run_sand_vulkan.ps1 -Clip snow-column
```

雪の軌道は MPM3 形式で保存する。MPM2 までの砂の軌道はそのまま再生できる。雪の再生では白い粒と雪煙を使い、砂の鉱物色と風紋は無効になる。

```powershell
python tools/mpm/test_compare.py
python tools/mpm/test_scenes.py --gpu
python tools/mpm/check.py friction-1 friction-2 friction-3 friction-4
```

## 薄層 3D の砂柱実験

![同じ断面から始めた砂柱の1秒後。右は奥行き方向にも広がる](../../docs/sand/slab.png)

[比較動画](https://shaderlab-sand-films.perfectmap4.chatgpt.site/#slab)は 1/4 倍速。最後に右の視点だけが動く。

実験室の「別実験　2D と薄層 3D の砂柱を計算」でブラウザーを開く。これは条件固定の別実験で、上の砂質スライダーは使わない。コマンドでも実行できる。NumPy のみで動作し、Windows アプリのビルドや GPU は不要。

```powershell
python tools/mpm/slab.py --depth 3 --name slab
python tools/mpm/test_slab.py
```

- 初期厚みは 1～6 セル。出力は build/slab.html と build/slab.npz。同名の実験結果は更新する。HTML はオフラインで再生、停止、時間移動、視点変更ができる。
- NPZ の planar、volume は順に配列形状 (151, 512, 2)、(151, 1024 × 厚み, 3) の位置記録。時刻 0 を含む 60 Hz、単位はセル。x は左右、y は高さ、z は奥行き。HTML の位置精度は 1/512 セル。
- 初期断面は幅 8、高さ 16。平面の全点を奥行き方向に 0.5 セル間隔で複製する。各点の質量は 2D で 1/4、3D で 1/8。初期密度と断面を合わせ、2D は単位厚みとして扱う。
- 2D は 9 節点、3D は 27 節点へ二次 B スプラインで転送する。応力には対数ひずみと一定摩擦係数 0.61 の降伏条件を使う。床摩擦 0.8 は水平速度ベクトル全体に適用する。奥行きは初期条件であり、壁で初期厚みに拘束しない。
- 今回の比較は小規模な CPU 参照計算。両側とも制作版の μ(I)、圧密、静止処理を含まない。既存の MPM2、V キーの奥行き表示、DX12/Vulkan の再生コードから独立している。粗い格子に由来する筋や点の偏りが残りうる。

初期厚み 3 の試行で、2.5 秒時点の全点の左右幅は平面で約 36.2、立体で約 19.9 セル。立体の奥行き幅は約 15.4 セル。ここでは最大値と最小値の差を使い、比較レポートの中央 98% 幅とは区別する。

## 薄層 3D の雪柱実験

実験室の「別実験　2D と薄層 3D の雪柱を計算」で雪の断面と薄層 3D を計算し、ブラウザーで開く。材料の欄で雪を選んでいるときは、その雪質（新雪、圧雪、湿雪）を使う。コマンドでは `--material snow` と `--preset` を指定する。

```powershell
python tools/mpm/slab.py --material snow --preset powder --name snow-slab
python tools/mpm/slab.py --material snow --preset packed --name snow-packed-slab
python tools/mpm/test_slab.py
```

出力は build/snow-slab.html と build/snow-slab.npz。断面と薄層で同じ雪の構成モデルを使い、固定コリオテーション弾性と特異値クランプで計算する。厚みや粒子数、時刻、保存形式は砂柱の実験と同じ。雪の粒子は白から青灰で描き、鉱物色と風紋は使わない。

この小さな実験では密度 1、高さ 16 セルの柱に合わせ、2D の実験室の μ と λ を 1/8 に縮小している。床摩擦、圧縮限界、引張限界は雪質ごとの値を使う。2.5 秒後の高さは、砂柱が床上で約 2.3 セルまで崩れるのに対し、新雪は約 11.1 セル、圧雪は約 12.3 セル、湿雪は約 10.6 セルを保った。数値は格子単位の映像用調整で、実際の雪の硬さではない。

## 高解像度 3D 雪 MPM

実験室の「別実験　高解像度 3D 雪 MPM を計算」で、GPU を使った 3D の雪塊シミュレーションを計算し、ブラウザーで開く。材料の欄で雪を選んでいるときは、その雪質を使う。コマンドでも実行できる。

```powershell
python tools/mpm/bake3d.py --preset powder --name snow3d
python tools/mpm/bake3d.py --preset powder --scene collapse --name snow-collapse
python tools/mpm/test_snow3d.py
```

- 96 × 80 × 96 の格子、102,400 粒子（1 セルに 8 点）、1 フレーム 8 サブステップで 3 秒間を計算する。出力は build/snow3d.html と build/snow3d.npz。
- 既定のシーン `rolling` では、20 × 32 × 20 セルの雪塊が、床の上を滑らずに転がる半径 9 セルの球（中心 48, 9, 48、x 方向に振幅 6 セル・周期 280 フレームで往復）の上へ落ちる。`--scene sphere` は球を静止させ、`--scene collapse` では球を置かず、床に置いた雪塊を崩す。
- 雪の構成モデルは固定コリオテーション弾性と特異値クランプに加え、塑性体積変化 J_p による圧縮硬化と引張軟化（Stomakhin et al. 2013）を使う。μ と λ は `exp(ξ (1 - J_p))` で変化する。
- 3D の極分解は反復法、対称 3×3 行列の固有分解はヤコビ法で WGSL に実装している。床摩擦、壁、速度上限は 2D の実験と同じ考え方を使う。
- 障害物は球で、格子節点が球の内側なら速度を 0 にし、粒子位置を球面の外へ射影する。球は摩擦なしの固い壁として働き、雪は球の上に載り、周りへ崩れ落ちる。`rolling` では球の中心を x 方向に `6 sin(2πt/280)` セル動かし、転がりに合わせて陰影も回転させる。
- ビューアは WebGL の 3D 表面メッシュ。粒子の密度場を格子に広げ、Surface Nets で四角形メッシュを作り、密度勾配から法線を求めて陰影を付ける。球も陰影付きで描く。ドラッグで回転、ホイールでズーム、ボタンで正面・斜め・上からに切り替える。再生は 30 fps、時間は 0〜3 秒。
- 雪煙は、密度の低い表面付近を速く動く粒子（1 サブステップに 0.45 セルより速い）から最大 1,600 点を選び、柔らかい点としてメッシュに重ねて描く。雪塊が球に当たる 0.4 秒ごろから出始め、0.9 秒ごろに最大になり、2.5 秒ごろに消える。
- 球のシーンは初期メッシュが約 4,800 頂点・9,600 三角形、3 秒後は約 7,100 頂点・14,200 三角形。雪煙を含む全フレームのデータを量子化して gzip で埋め込む。HTML は約 11.5 MB。
- 初期の幅は約 19.7 セル、高さは約 31.7 セル。3 秒後の左右幅（第 5〜95 百分位）は約 37.7 セル、高さの第 99 百分位は約 24.6 セル。球の上に残った雪の頂点は約 27.8 セル。間引いた粒子の球中心からの最短距離は 9.0 セルで、球の内側へは入らない。
- NPZ には間引いた粒子位置（3 点に 1 点）と時刻を保存する。表面メッシュと雪煙は保存せず、HTML 用に計算時に作る。
- 2D の雪モデルと薄層 3D の実験は従来どおり。こちらは GPU 版の高解像度実験で、障害物は球 1 個だけ（静止または決められた転がり運動）で、複数材料や陰的解法は含まない。`snow3d.html` は `__DATA__` を置き換えるテンプレートで、計算結果は `build/` に書き出す。
