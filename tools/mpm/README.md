# 2D MLS-MPM で砂を比較する

[計算済みの比較レポート](../../docs/sand/friction-study.zip)を展開し、friction.html をブラウザーで開く。オフラインで再生できる。まずは 2 秒前後で止め、幅と平均速度を切り替える。CSV は 4 条件 × 720 コマ。

![12 秒後の砂柱の幅と全時間の推移](../../docs/sand/mpm-study.png)

## 条件を一つだけ変える

リポジトリ直下で Python 3.11 以降と WebGPU 対応環境を使う。比較だけなら Windows のアプリのビルドは不要。

```powershell
python -m pip install -r tools/mpm/requirements.txt
python tools/mpm/compare.py --scene column --name friction --sweep friction 0.39 0.55 0.61 0.78
```

乾砂の既定値から指定した項目だけを変え、順に計算する。指定できるのは friction、cohesion、floor、gravity、dome 専用の radius。シーンは column（既定）、pour、dome、jets。値は 2～4 個。上の例では約 365 MiB の軌道を build/friction-1.mpm から friction-4.mpm に保存する。同名の軌道があれば計算前に停止するため、再実行時は保存名を変える。

## 既存の軌道を比較する

```powershell
python tools/mpm/compare.py friction-1 friction-3 --name pair
```

同じシーンの MPM2 キャッシュを使う。build/pair.html と build/pair.csv を生成し、同名のレポートは更新する。実験室の比較ボタンは comparison.html と comparison.csv を使う。MPM2 にソルバーの版は記録されないので、条件を切り分けるには同じ版で作った軌道を選ぶ。

- 図は 240 × 112 セルの物質点数を 0、1、2、3 以上の 4 段階で示す。奥行き表示や粉塵の影響は含まない。
- 幅は横位置の 99 百分位と 1 百分位の差、高さは床からの 99 百分位。全体の外接寸法とは異なる。平均速度は全物質点の速さの算術平均。注砂中は空中の粒も含む。
- 左右の位置制限から 1.5 セル以内に物質点があれば注意を表示する。接触力の測定ではない。
- 例は 8,192 点、床摩擦 0.8、粘着力 0、重力 0.018、乱数シード 731。12 秒後の幅は順に 225.14、166.81、150.72、117.27 セル。最初の条件は壁の影響を受けうる。実砂の物性値への換算はしていない。

## 実装と検証

シーンと設定は scenes.py、発生と計算の制御は bake.py、格子への転送・応力更新・粒子への転送は sand.wgsl にある。[物理モデルと近似](../../REFERENCE.md#2d-mls-mpm-replay)を参照。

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
- 初期断面は幅 8、高さ 16。奥行き方向を 0.5 セルごとに区切り、各区間で位置を固定シードでずらす。各点の平均断面位置と前後対称性を保つ。各点の質量は 2D で 1/4、3D で 1/8。初期密度と断面を合わせ、2D は単位厚みとして扱う。
- 2D は 9 節点、3D は 27 節点へ二次 B スプラインで転送する。応力には対数ひずみと静摩擦係数 0.61 から始まる速度依存の降伏条件を使う。床摩擦 0.8 は水平速度ベクトル全体に適用する。奥行きは初期条件であり、壁で初期厚みに拘束しない。
- 今回の比較は小規模な CPU 参照計算。両側とも簡略化した μ(I) 則と支持状態に応じた減衰を使う。制作版の圧密処理は含まない。既存の MPM2、V キーの奥行き表示、DX12/Vulkan の再生コードから独立している。粗い格子に由来する筋や点の偏りが残りうる。

HTML 左側は平面の各物質点に固定の表示奥行きを持たせた 2.5D 表示。右側は計算した奥行きを使う。両側の細粒模様と影は描画用で、個々の細粒の衝突は計算していない。上のリンク先の動画は旧版。

初期厚み 3 の試行で、2.5 秒時点の全点の左右幅は平面で約 28.2、立体で約 18.2 セル。立体の奥行き幅は約 14.4 セル。ここでは最大値と最小値の差を使い、比較レポートの中央 98% 幅とは区別する。

### 摩擦と静止を分けて比べる

```sh
python tools/mpm/slab.py --model constant --name constant
python tools/mpm/slab.py --model rate --name rate
python tools/mpm/slab.py --model settle --name settle
python tools/mpm/slab_metrics.py build/constant.npz build/rate.npz build/settle.npz
```

constant は旧版の一定摩擦、rate は速度依存の摩擦、既定の settle はさらに支持された密な領域の局所回転と低速の並進を減衰する。転がり抵抗を意識した近似で、粒同士の接触トルクは解いていない。描画粒径と力学モデルの代表粒径は独立。

width98 と depth98 は最終コマの第99百分位と第1百分位の差、height99 は床からの高さの第99百分位。aspect_deg はこの高さと半幅から計算した見かけの角度で、安息角の測定値ではない。peak_step と tail_step は全点のコマ間移動距離の平均について、全期間の最大値と末尾30区間の平均値を示す。単位はセル。

## 波による砂柱の湿潤

隣の ShaderLabLiquid で liquid/README.md の shore_profile を実行してから、
ShaderLab 直下で次を実行する。

```sh
python tools/mpm/shore.py ../ShaderLabLiquid/build/shore.csv build/shore.npz
```

NPZ の particles は 720 コマ × 8192 粒子 × (x, y, 湿潤度)、depth は入力水深 (m)。
240 列の水深を各粒子の水平位置で参照し、床から縦 1 セルを 5 cm と仮定する。
水没中は時定数 0.18 秒で湿潤度が 1 に近づき、露出後は 6 秒で約 37% に減る。
時間は表示時間基準。凝集力の下限は湿潤度に比例し、最大で damp の 0.09。
これは砂柱への一方向入力で、浸透流、流体力、地形の水側への反映は含まない。

## 海岸の双方向連携

`coastal.Transects` は沖から陸へ向かう9断面を同じWebGPUのMPM格子に配置する。
各断面は12行を専有し、粒子の移動範囲を3〜9行に制限して補間の範囲を分ける。
1断面は1,856粒子で、全体は16,704粒子。格子幅5 cm、初期厚10 cm。
岸に沿う位置は −16〜16 m を4 m間隔、岸沖位置は −6〜5.95 m を5 cm間隔とする。

`Transects.step(depth, speed)` に形状 (9,240) の底面からの水深 m と
陸向きを正とする流速 m/s を渡す。毎秒60回、各回8サブステップで更新する。
粒子が浸かった割合と底面からの距離に応じて流れによる運動量を与え、
飽和時は凝集力を弱める。0.36 tanh(u / 1.08) は流速を格子単位に換算しながら
大きな入力を制限する近似で、濡れによる凝集の係数も実測に合わせた値ではない。
戻り値は粒子の水平質量分布から求めた、初期状態からの堆積厚の差 m。
断面間を移動する粒子や浮遊砂は扱わない。

```sh
python -m pip install -r tools/mpm/requirements.txt
python tools/mpm/test_coastal.py
python tools/mpm/test_scenes.py --gpu
```

波の初期化、断面の補間、地形フィードバック、キャッシュ生成は
[ShaderLabLiquid の連携手順](https://github.com/lagmajin/ShaderLabLiquid/blob/work/README.md#砂のmpmと波を双方向に連携する) を参照。

### 断面間の表層砂

`littoral.Littoral` は断面MPMに重ねる表層砂を、波と同じ格子上で更新する。
引数は格子形状と格子幅 m。`step(water, depth, bed, dt, film)` は順に
浅水場（第4、5成分が沿岸・岸沖流速 m/s）、水深 m、砂面変位 m、時間刻み s、
水膜厚 mm を受け取る。標準設定は96×256、18 cm、60 Hz。NumPy と SciPy を使用する。

- 隣り合うセルで同じ砂の流出入量を使う。境界で輸送を弱め、閉じた領域で堆積量と侵食量を釣り合わせる。
- 排水は水膜厚の減少を供給とする近似。局所勾配で横へ流れ、沖方向へ移動しながら減衰する。
- `change` は初期からの表層砂の変位 m。`crossings` は沿岸方向の全境界を通った量の絶対値の累積 m³。
  同じ砂が複数回数えられるので、海岸から失われた砂の量には使わない。
- `alongshore=False` で排水と砂の横移動を止め、各列の収支を独立に保つ。
  MPMの各粒子は断面内を動き、断面間の表層砂は格子の連続量として移動する。

```sh
python -m pip install scipy
python tools/mpm/test_littoral.py
```
