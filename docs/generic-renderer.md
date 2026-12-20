# 汎用レンダラのアーキテクチャ（Houdini/Blender クラスの CG 向け）

これは 27/28/30 のようにシーンをシェーダーへ直書きする方向から、
シーン内容（ジオメトリ、材質、ライト、カメラ、ボリューム、アニメーション）と
レンダリング（交差、BSDF、光サンプリング、ボリューム、積分、後処理）を
分離するための設計メモです。目的は、Houdini/Blender 系の手続き的/外部アセットを
同じレンダラで扱い、DX12/Vulkan の両方で再現性と性能を測れるようにすることです。

## 設計原則

- **データとレンダラの分離**: シーンはデータ（JSON/glTF/USD など）で記述し、
  レンダラはメッシュ/材質/ライト/カメラ/ボリュームのバッファを受け取る。
  シェーダーにシーン定数を埋め込まない（プロトタイプのコード生成は例外）。
- **単位と座標の明示**: メートル、Y-up（アプリの 28/30 と合わせる）、
  right-handed か left-handed か、時間の起点/フレームレートをシーンに明記。
  glTF は Y-up、Houdini はしばしば Z-up なので、import 時に変換を1か所に集約。
- **決定的なサンプリング**: ピクセル/標本/時間/オブジェクトIDからシードを作る。
  API/ドライバが変わっても同じシードなら同じ乱数列。画像比較は同じ
  フレーム数/解像度/サンプル数で行う。
- **段階的な高度化**: まずプリミティブ/三角形、PBR、直接光、空、高さフォグ。
  次に BVH/インスタンシング/テクスチャ/メッシュ取り込み、次に DXR/面積ライト/
  ボリュームの多重散乱、最後にデノイズ/時間蓄積/リアルタイム。
- **検証可能性**: DX12/Vulkan のパリティ、64/128 spp の収束、再現性、
  性能（ms/画素/メモリ）、リファレンス画像の回帰テスト。

## 研究の重心（4本柱）

このリポジトリでは以下を中核にする。汎用シーン/アセットはこれらを支える基盤で、砂/ヘッドランドはデータソース/ユースケースとして扱う。

1. **シェーディング**: PBR/BSDF（拡散/金属/鏡面/誘電体/Transmission）、サンプリングと MIS、複数バウンス、多重散乱、材質/テクスチャ/色空間。指標: エネルギー/色かぶり、BSDF/光のサンプリング収束、MIS の分散。
2. **ボリューム**: 均質/高さ/3D テクスチャの媒質、デルタ/ヌル、ステップ/乗算型、in-scatter/transmittance、カメラ/光経路、影、多重散乱、大気との結合。指標: ステップ/アルベド/位相の収束、光経路 in-scatter の寄与、transmittance の解析/数値比較。
3. **レイトレーシング**: パストレース（NEE/MIS/RR/バウンス）と DXR/ソフトウェア、BVH/BLAS/TLAS、適応サンプリング/デノイズ/時間蓄積。指標: spp 収束、DX12/Vulkan パリティ、決定性、性能/メモリ。
4. **物理カメラ**: 薄レンズ/DOF、焦点距離/センサ/FOV、F値/焦点距離、EV100/露出補正、シャッター/モーションブラー、画素/アスペクト/フォーマット。指標: 被写界深度/ボケの形状、露出/EV100 の変換、FOV/アスペクト、シャッター/モーションの再現。

現在の状態: 28/30 は物理カメラ + 大気/フォグ + パストレースの参照、27 は DXR のオフライン経路追跡の参照。30 は高さフォグのカメラ in-scatter/光・バウンス transmittance まで。未着手/弱いのは、メッシュ/UV/テクスチャ（取り込みは簡易プロトタイプ）、面積ライト、光経路のボリューム in-scatter/多重散乱、デノイズ/時間蓄積、リアルタイムの低 spp、汎用ローダ/BVH（BVH は簡易プロトタイプ）の実装。

## レイヤ

1. **オーサリング/アセットパイプライン**
   - Houdini の ROP/USD/JSON、Blender の glTF/FBX、OBJ など。
   - シーングラフ（親子/変換/インスタンシング）、アニメーション（曲線/フレーム）。
   - メッシュ（頂点/法線/UV/インデックス/頂カラー/ブレンドシェイプ?）、
     粒子/ボリューム（VDB/密度/位相）、テクスチャ（sRGB/linear/ノーマル/粗さ）。
   - 単位/座標/カメラ/ライトのエクスポート規約。importer は1つの
     `SceneAsset` 形式に正規化し、レンダラは形式を知らない。
2. **シーン記述/ローダ**
   - JSON（人間が編集/検証しやすい）やバイナリ（大きい/速い）。
   - シーングラフ、インスタンシング、マテリアル/ライト/カメラ/ボリュームの
     参照、時間範囲/フレームレート。
   - バリデータ（必須フィールド、単位、範囲、参照の存在、面の向き、NaN/Inf）。
3. **シーンプロセッサ**
   - BVH/BLAS/TLAS の構築（CPU または GPU）、インスタンシングの展開、
     テクスチャのアップロード/圧縮、ライトのバイニング/クラスタリング、
     ボリュームの表現（3D テクスチャ、ヒルズ/高さフォグ、解析的）。
   - 動的シーン（アニメーション/シミュレーション）の更新戦略（差分/再構築）。
4. **GPU レンダラ**
   - 交差: BVH トラバース、DXR インライン ray query またはソフトウェア。
   - BSDF: 拡散/金属/鏡面/誘電体/Transmission/薄膜?（まずは PBR の主要項）。
   - 光: 方向/点/面積/環境。NEE と BSDF サンプリングの MIS、ソフトシャドウ。
   - ボリューム: デルタ/ヌルトラッキング、ステップ/乗算型、in-scatter と
     transmittance、光経路/カメラ経路、影と多重散乱。
   - 積分: パストレース（NEE/MIS/RR/バウンス）、リアルタイム用の低 spp/
     時間蓄積/デノイズ。被写界深度/モーションブラー/カメラ。
   - 後処理: ブルーム、トーンマップ、色管理、ディザ、Denoiser。
5. **アプリ/レンダラ抽象**
   - シェーダーコンパイル/ホットリロード、リソースのバインド、
     フレームインフライト、キャプチャ、DX12/Vulkan の差異吸収。
   - オフライン（高 spp/静止画）とリアルタイム（低 spp/蓄積）のモード。
   - シーン/シェーダーのホットリロード、ヘッドレスキャプチャ。
6. **検証**
   - 同じシーン/カメラ/サンプル数で DX12 vs Vulkan、再実行の決定性。
   - spp 収束（64/128/256）、ノイズ/エネルギー/色かぶりの指標。
   - 参照画像の回帰、性能/メモリ、未対応機能の明示。

## 既存コードとの対応

- `27_headland.hlsl` / `headland_dxr.cpp` / `shaders/headland/path.hlsl`:
  DXR 1.1 のインライン ray query、BLAS/TLAS、オフラインのパストレース、
  ヘッドランド固有の水/泡/岩の BSDF と媒質。レンダラの骨子（BVH/ray query/
  パス/サンプル数）は再利用できるが、BSDF/光/ボリュームは一般化が必要。
- `28_cinematic.hlsl` / `30_path_cinematic.hlsl`: 解析的な形状/マテリアル/光を
  シェーダーに直書きしたリアルタイム/パストレースの参照実装。30 は
  高さフォグのボリューム輸送（カメラ in-scatter + 光/バウンスの解析
  transmittance）まで。汎用化ではこの部分をシーンデータ/BSDF/光に分解する。
- `shaders/lib/`（physical_camera, atmosphere, volumetrics, bloom, post）:
  カメラ/大気/ボリューム/ブルーム/トーンマップの再利用可能な部品。汎用レンダラの
  ライブラリとしてそのまま使える。
- 砂/ヘッドランドのシミュレーション（`liquid/`, `tools/`）はジオメトリ/粒子/
  ボリュームのデータソース。レンダラとは別に、シーンメッシュ/ボリュームへ
  書き出すアダプタが必要。

## シーンスキーマ（例）

JSON の例。実装ではメッシュは外部アセット（glTF/OBJ/自前バイナリ）か、
インラインの頂点/インデックスで表現する。最初はプリミティブ（sphere/box/plane）
と三角形、メッシュの順に拡張する。

```json
{
  "version": 1,
  "units": "meter",
  "up": [0, 1, 0],
  "camera": {
    "position": [0, 1.15, -6.5],
    "target": [0, 1.55, 1.0],
    "up": [0, 1, 0],
    "focalLengthMm": 38.0,
    "sensorHeightMm": 24.0,
    "fNumber": 2.8,
    "focusDistance": 3.54,
    "exposureEV100": 8.0,
    "exposureComp": 0.0,
    "shutterAngle": 180.0
  },
  "previousCamera": {
    "position": [-0.2, 1.15, -6.5],
    "target": [-0.2, 1.55, 1.0]
  },
  "environment": {
    "type": "atmosphere",
    "rayleighScattering": [5.8e-6, 13.5e-6, 33.1e-6],
    "mieScattering": 3.2e-6,
    "mieExtinction": 3.6e-6,
    "mieAnisotropy": 0.76,
    "sunDirection": [-0.16, 0.10, 1.0],
    "sunIntensity": 70.0,
    "steps": 24
  },
  "materials": {
    "copper": { "albedo": [0.95, 0.42, 0.17], "metal": 0.9, "rough": 0.045, "emission": [0,0,0], "emissionStrength": 0.0 },
    "stone": { "albedo": [0.105, 0.098, 0.086], "metal": 0.0, "rough": 0.82, "emission": [0,0,0], "emissionStrength": 0.0 },
    "ground": { "albedo": [0.038, 0.033, 0.028], "metal": 0.0, "rough": 0.055, "emission": [0,0,0], "emissionStrength": 0.0 }
  },
  "objects": [
    { "name": "hero", "type": "sphere", "center": [-0.78, 0.98, -3.05], "radius": 0.40, "material": "copper", "transform": null },
    { "name": "gem", "type": "sphere", "center": [0.95, 0.75, -2.85], "radius": 0.27, "material": "gem", "transform": null },
    { "name": "floor", "type": "plane", "center": [0, 0, 0], "normal": [0, 1, 0], "size": [100, 100], "material": "ground", "transform": null }
  ],
  "lights": [
    { "type": "sun", "direction": [-0.16, 0.10, 1.0], "color": [1, 1, 1], "intensity": 70.0, "angularRadius": 0.006 },
    { "type": "point", "position": [-2, 3, 0], "color": [0.6, 0.7, 1.0], "intensity": 5.0, "radius": 0.0 },
    { "type": "ambient", "color": [0.05, 0.08, 0.16], "intensity": 1.0 }
  ],
  "volume": {
    "type": "height_fog",
    "density": 0.018,
    "extinctionScale": 1.35,
    "heightScale": 2.4,
    "anisotropy": 0.58,
    "color": [1, 1, 1]
  },
  "animation": { "fps": 24, "duration": 0, "time": 0 }
}
```

`type` の例: `sphere`（center/radius）、`box`（center/size）、
`plane`（center/normal/size）、`mesh`（`asset` に glTF 2.0 `.gltf` パス、
`material`）。ライトは `sun`（方向/円盤角）、`point`（位置/
範囲/強度）、`area`（矩形/球、将来）、`ambient`/環境。ボリュームは
`height_fog`、`uniform`、`texture`（VDB/3D texture、将来）。

### メッシュ（glTF サブセット）

- `mesh` オブジェクトは `asset` で `.gltf` を参照する（シーン JSON からの相対）。
  `tools/gltf_mesh.ps1` が JSON `.gltf` / 外部 `.bin` / base64 data URI、
  ノード階層（matrix または TRS）、`TRIANGLES` プリミティブ、
  POSITION/NORMAL/indices を読み、ワールド座標の三角形へ展開する。
  法線は逆転置行列で変換し、NORMAL が無ければ面法線を生成する。
- `tools/gen_scene.ps1` は重心ソートの median split で BVH（葉は最大4三角形、
  各節点の bbox は union）を構築し、三角形を葉順に並べ替える。生成物は
  `scene_generated.hlsl`（オブジェクト/材質/ライトの定数とバッファ宣言）と
  同じ場所の `scene_generated.bin` の2つ。バイナリは `SLM1` ヘッダ +
  三角形（112 バイト）+ BVH 節点（48 バイト）で、レコード内は `float4`/`int4`
  のみにして DXIL と SPIR-V のレイアウトを一致させている。64 KB の静的
  グローバル定数データ上限はなく、数千三角形でも扱える。
- アプリ（`src/main.cpp`）はシェーダー横の `scene_generated.bin` を読み、
  `IRenderer::setSceneGeometry` で GPU バッファへアップロードする。DX12 は
  ルートシグネチャの SRV `t5`（三角形）/`t6`（BVH）、Vulkan はバインディング
  5/6 の storage buffer に割り当てる（未ロード時はダミー 1 要素をバインド）。
  `31_generic_path.hlsl` は AABB スラブテスト + 固定長スタック（64）の反復
  BVH 走査（子は near-to-far）で Möller–Trumbore 交差と重心補間法線を行う。
  BVH と総当たりの出力はピクセル一致する（DX12/Vulkan とも 1280・5120
  三角形で確認）。
  例: `scenes/gltf_still_life.json` は `still_life.json` の柱 box を
  `scenes/assets/cube.gltf`（TRS 付き立方体メッシュ）に置き換えたもの。
- 複雑な検証シーンは `scenes/complex_showcase.json`。`tools/make_complex_scene.ps1`
  がプロシージャルな glTF メッシュ（トーラス 2304 三角形、トーラスノット 4096、
  UV 球 32x64 × 4、シリンダー × 2）と配置違いの `.gltf`（同一 `.bin` を共有し
  TRS だけ変える）を `scenes/assets/` に生成し、15 オブジェクト・27,264 三角形
  （BVH 16,383 節点、`scene_generated.bin` 約 3.8 MB）のシーンを作る。金属
  （金/銅）、MaterialX の gem/stone/ground、セラミック、発光球、太陽 + 色付き
  点光 2 つ + ambient、高さフォグ、薄レンズ DOF を含む。DX12/Vulkan の両方で
  480x300・128 spp が 10 秒前後で完走し、画像も一致する。
- `scenes/pool.json` は 25 cm 角のタイルとプールの縁を使う。
  `photonMap.center` を指定すると水中にも固定の高密度格子を使い、補助の集光模様を省く。
  `halfExtent` は格子の半幅、`emissionWidth` は太陽光に垂直な射出面の一辺（m）。
  格子外の集光は欠ける。`gain` と `maxSunFraction` は見た目を調整する倍率と上限。
- 水の検証シーンは `scenes/water_showcase.json`。`tools/make_water_scene.ps1` が
  ガラスコップ（外壁/底面/縁/内壁/内底の閉じたメッシュ）と水（ガラス内壁から
  1.8 mm の空気層を挟んだ閉じた円柱、上面は壁に向かって立ち上がるメニスカス）を
  glTF で生成する。`ocean` の水位は `center.y`。シーンの `displacedSwells: true` で
  長波 2 成分の高さを交差判定に使い、短波は法線に加える。最大 14 区間と二分法 4 回で
  探索するため、水平に近いレイは波頭を見逃しうる。既定は平面交差。
  `waveWarp` は波の位相をずらし、`rimLight: false` は水面の縁取りを無効にする。
  シーンの `whitecaps: false` で白波を止める。
  水中には小さな空気泡を配置する（1 つの球メッシュを glTF ノードの TRS 違いで
  再利用）。影レイは誘電体をスキップせず Fresnel ルーレットで屈折させて太陽まで
  通すので、コップが台座に実際の影と屈折コースティクスを落とす。加えて
  フォトンマップのパス（`PSPhoton`）が太陽フォトンを追跡して world-space の
  3D グリッド（`RWStructuredBuffer<uint4>` u7、固定小数点 RGB、トライリニア
  デポジット）に蓄積し、本パスがヒット点でトライリニアに集光サンプリングする。
  フォトンは誘電体で Fresnel ルーレット屈折し、最初の拡散面に落ちる。グリッドは
  カメラのフォーカス点を中心に 2 x 1 x 2 m、192 x 96 x 192 セル。DX12/Vulkan 両方で
  同じシェーダーが動く（u7 は Vulkan では descriptor binding 7）。
  デバッグ用の AOV 出力は `--aov=N`（`capture_headless.ps1 -Aov N`）で切り替え、
  `iMouse.z` に載せる: 1 = コースティクス（log2(1+e)/16 で格納、e は太陽強度比。デコードは e = 2^(16y) - 1）、2 = ワールド法線、3 = 深度、
  4 = 主ヒットのアルベド、5 = 水中グリッドの断面、6 = 泡、7 = リム、
  8 = Direct Diffuse、9 = Indirect Diffuse、10 = Direct Specular、
  11 = Indirect Specular、12 = Roughness、13 = Shadow Visibility、
  14 = Fresnel、15 = Transmission、16 = Absorption（0 = 吸収なし）、
  17 = Volume Scattering、18 = Motion Vector（`previousCamera` への再投影
  オフセット。R/G = prev - current のピクセル差を 0.5 + 0.5*offset/解像度で
  エンコードし、0.5 = 静止。y は下向き。B = 前フレームで見えていないサンプルの
  割合で、1 = ディスオクルージョン（前カメラの背後も含む）。可視性は前カメラからの
  遮蔽レイで判定する（オフラインでは全シーンがあるため深度バッファのサンプル近似
  より厳密）。フィールドは camera から個別に上書きでき、省略時は camera と同じ
  = 静止）、19 = 相対標準誤差
  sqrt(var/N)/mean（赤 = サンプリング不足、緑 = 収束）、20 = NaN/Inf マスク、
  21 = Energy Error
  （赤 = throughput > 1 のサンプル、緑 = 1 以下のスケール）。
  デノイズは `tools/denoise.ps1` が法線/深度 AOV をガイドにした
  ジョイントバイラテラルの à-trous ピラミッド（5 反復、タップ間隔を 2 倍ずつ、
  既定 sigma 0.2 / 0.18 / 0.06。`-Method bilateral` で単発版も選べる）で行う:
  `.\tools\denoise.ps1 -Color captures\dn_0.png -Normal captures\dn_2.png -Depth captures\dn_3.png -Out captures\dn_0_denoised.png`
  （OIDN のような学習ベースではなく、依存なしの軽量版）。ショーケース用に一括実行の `tools/render_showcase.ps1` があり、シーン再生成 → AOV 0/2/4 のレンダリング → OIDN 適用までを 1 コマンドで行う（`-Vulkan` で Vulkan、`-SkipScene` でシーン再生成を省略）。`-Method oidn` を選ぶと Intel Open Image Denoise を使う: `.\\tools\\get_oidn.ps1` で公式バイナリ（Apache-2.0）を `tools/oidn` に取得し（gitignore 対象）、`-Color`/`-Normal`/`-Albedo` の AOV を渡す。RT フィルタは法線だけでは受け付けず、アルベドとセットで渡す必要がある。
  台座は UV 付きの箱メッシュ（面ごとにメートル単位の UV）にしてあり、
  `scenes/textures/wood095_color.jpg`（ambientCG Wood095、CC0）を
  `-Atlas` で読み込ませると `textureScale` 付きの材質が実テクスチャをサンプルする。
- 未対応: `.glb`、スパースアクセサ、スキニング、アニメーション、UV/テクスチャ、
  glTF マテリアルの自動取り込み（材質はシーン JSON 側で指定）、BVH の SAH
  構築やインスタンシング、GPU 上での構築。

## 材質入力（MaterialX）と Filament の参照

- 材質はインライン JSON に加えて `"materialx": "materials/xxx.mtlx"` を受け付ける。
  パスはシーン JSON からの相対。`tools/mtlx_material.ps1` が `standard_surface` /
  `open_pbr_surface` / `gltf_pbr` と、定数・`multiply`/`add`/`mix`/`clamp`/`convert`
  のノードグラフを評価して `albedo`/`metal`/`rough`/`emission`/`emissionStrength` に
  変換する。現行スキーマで表せない入力（coat、sheen、MaterialX 側の IOR/transmission など）は
  無視してバリデータが WARN を出す。JSON 側の値は MaterialX の値を上書きできる。
  JSON の材質は任意で `transmission`/`ior`/`absorption` を持て、31 は滑らかな
  誘電体（Fresnel 反射/屈折の確率的選択 + 経路長の Beer-Lambert 吸収）として扱う。
  `rough` が 0 より大きい誘電体は界面法線を円錐内で揺らして反射/屈折をぼかす。
  `scatter`（1/m）は媒質内の散乱係数で、区間ごとの単散乱近似（空 + 太陽の
  局所環境放射 × `sigma_s`）として水の内部を明るくする。
  `subsurface`（1/m）は不透明材質の内部散乱で、閉じたメッシュ内を等方散乱の
  ランダムウォーク（最大 6 歩、距離は最大チャンネルの指数分布、減衰は
  チャンネルごとの Beer-Lambert）として辿り、太陽方向の残り厚みで
  透過光を重み付けする。境界に出たら通常のパスとして継続する。
  `scenes/sss_demo.json` がワックス/翡翠/大理石球の例。
- 三角形メッシュは `TEXCOORD_0` を読み込み、ヒット時に重心座標で補間した UV を
  返す。`textureScale`（0 で無効）を持つ材質は、ハーネスの t3 アトラススロット
  （`Texture2D SandAtlas`）を `uv * textureScale` でサンプルし、sRGB デコード
  した値をアルベドに乗算する。画像のデコードはツール側
  （`tools/pack_texture.ps1` が JPG/PNG → RGBA8 raw）で行い、
  `capture_headless.ps1 -Atlas <image[,image...]>` が `--atlas=`/`--atlasw=`/`--atlash=`
  としてハーネスに渡す。C++ 側は raw ピクセルを既存のアトラスに差し替えるだけ。
  複数画像は縦に積んだ 1 枚のアトラスになり（レイヤー 0 = アルベド、
  1 = 接空間法線（+Y up）、2 = ラフネス）、材質の `textureMaps`
  （`color`/`normal`/`rough` のカンマ区切り）が使うレイヤーを選ぶ。
  法線は三角形の UV から接線を求めて TBN でワールド空間に変換し、
  ラフネスはグレースケール値を `rough` に上書きする。
  任意の `pattern`（`wood`/`sand`/`stone`）はワールド座標の手続き型ノイズで
  アルベドを変調し、テクスチャなしプリミティブの「塗り壁感」を減らす。
- 例: `scenes/mtlx_still_life.json` と `scenes/materials/*.mtlx`。
  検証は `tools/validate_scene.ps1`、生成は `tools/gen_scene.ps1`。
- `mesh` オブジェクトは `"asset": "assets/cube.gltf"` で glTF 2.0 の三角形メッシュを
  取り込む（`tools/gltf_mesh.ps1`）。例: `scenes/gltf_still_life.json`。
- MaterialX は材質データ/シェーディングモデルの参照、Filament はリアルタイム
  描画（PBR パラメータ、マテリアルバリアント、フレーム構成、トーンマップ）の
  参照として使う。どちらも中核のパストレース/ボリューム/物理カメラの参照では
  ない。詳細と対応表は `docs/materialx-filament.md`。
- その他の参照・流用候補（cgltf、pbrt-v4、Mitsuba 3、tinybvh、FidelityFX、OpenVDB、
  Falcor など）とライセンス/優先度は `docs/reference-libraries.md`。

## 実装の段階（4本柱を優先）

スキーマ/バリデータは済。ローダと汎用パストレースを並行で進め、以下は
シェーディング → ボリューム → レイトレーシング → 汎用シーン/メッシュ →
リアルタイムの順で、中核技術の実験/拡張を優先する（汎用データは並行して用意）。

1. **物理カメラ + シェーディング/BSDF**
   - 薄レンズ/DOF、焦点/絞り/露出/EV100/シャッターの基準とテスト。
   - PBR BSDF（拡散/金属/鏡面/誘電体）、サンプリング/MIS、複数バウンス、
     材質/テクスチャ/色空間の参照実装と収束/エネルギー試験。
2. **ボリューム**
   - 均質/高さ/3D テクスチャ、デルタ/ヌル、ステップ/乗算型、in-scatter/
     transmittance、カメラ/光経路、影、多重散乱、大気結合。解析/数値の
     transmittance 比較と、ステップ/アルベド/位相の収束。
3. **レイトレーシング/積分**
   - ソフトウェアパストレース（プリミティブ/三角形、NEE/MIS/RR）→ BVH →
     DXR インライン ray query。適応サンプリング/デノイズ/時間蓄積。
   - 27 の DXR 骨子と 30 のソフトウェア実装を再利用。
4. **汎用シーン/ローダ/BVH/メッシュ/テクスチャ**
   - JSON のローダ/シーンバッファ、インスタンシング、UV/テクスチャ、
     glTF/OBJ/USD、メッシュ/ブレンド/動的更新。スキーマ/バリデータは済。
5. **リアルタイム/デノイズ/時間蓄積/アセット・シミュレーション連携**
   - 低 spp のリアルタイム、時間蓄積/再投影、デノイズ、モーションブラー/
     被写界深度、Houdini/Blender のエクスポートとシミュレーション結果
     （粒子/メッシュ/VDB）のシーンバッファ化、ホットリロード/ヘッドレス/バッチ。

## 検証/落とし穴

- DX12/Vulkan の数学/サンプリング/浮動小数点の差、ブルーム/ポストの順序、
  色空間（sRGB/linear）、テクスチャのフィルタ/ミップ、単位/座標/規約。
- パストレースのバイアス（NEE/MIS の欠落、光のサンプリング、BSDF の PDF、
  ボリュームの transmittance/ in-scatter、RR の処理）。
- 性能: 総当たり vs BVH、spp/バウンス/ボリュームステップ、1フレームの
  ワークフロー（オフライン/リアルタイム）、メモリ/テクスチャ。
- 「アーニョルド/カルマ相当」は機能の一致ではなく、物理的に妥当な光/材質/
  ボリュームと、用途に合うノイズ/速度/精度のバランスとして定義する。
## 水面の連番と動画

`./build.ps1` でホストを更新してから、リポジトリ直下で実行する。

```powershell
./tools/render_water_sequence.ps1 -Scene water_showcase -Frames 48 -Fps 24 -Width 512 -Height 288 -Samples 16
./tools/render_water_sequence.ps1 -Scene pool -StartFrame 24 -Frames 24 -Fps 24 -FramesOnly
```

出力先は captures 以下の新規フォルダ。指定する場合は `-OutDir` を使う。
BMP は表示用の 8 bit 画像。MP4 には FFmpeg を使い、OIDN があれば PNG も作る。
`-NoDenoise` はプレビューのノイズ除去を省き、`-FramesOnly` は BMP のみ保存する。
フレーム中心はシーンの animation.time にフレーム番号 / fps を足した秒数。
カメラの shutterAngle で波の露光時間を決める。カメラは固定で、雲はフレーム中心で評価する。
集光は露光中のフォトンを単一格子に蓄積する近似なので、高速な動きでは時間ごとの遮蔽と一致しない。

### シーンリニアの EXR 連番

ホストを再ビルドし、Python に numpy と opencv-python（OpenEXR 対応）を用意する。
通常の連番に `-Exr` を付ける。動画不要なら `-FramesOnly` も指定する。

```powershell
./tools/render_water_sequence.ps1 -Scene water_showcase -Exr -Frames 48 -Fps 24 -Width 512 -Height 288 -Samples 16
./tools/render_water_sequence.ps1 -Scene pool -Exr -Vulkan -FramesOnly -NoDenoise
python tests/hdr_sequence_test.py
```

- `raw/frame_000000.exr` は画素ごとのサンプル平均を RGB float32 で保存する。
  表示用のサンプル上限、ゲイン、露出、トーンカーブ、sRGB 変換を通さない。
  レンダラー独自の集光倍率などは含み、測光校正済みの値や ACEScg ではない。
- `denoised/` は同じ単位。OIDN があれば HDR モードで空間処理を行い、
  現在と前フレームから双方向のフローを推定する。逆投影した履歴は往復誤差、
  色差、近傍の分散で制限する。反射や透明物では誤対応や細かい光の消失があり得る。
  `-NoDenoise` で後処理を省略し、元の EXR と有効な補助画像を残せる。履歴は呼び出しごとに初期化する。
  分割出力では境界の前から数枚余分に計算し、編集時に重複を除く。
- 海面または法線マップのスペキュラ AA が有効な場合は、一次交差での未解像な法線分散を
  サンプルごとに [0, 0.25] に制限して平均し、`normal_variance/` に単一チャンネルの
  float32 EXR として保存する。背景の寄与は 0。海面は未解像な傾斜の共分散のトレースを使う。
  一時的な GPU 読み戻しの第 4 成分はガイド有効時だけ −1 − √v で完了を表す。
  追加の描画パスは不要。圧縮前の補助画像は 4 バイト × 幅 × 高さ × 枚数。
  `-NoVarianceHistory` でガイドの出力と利用を止め、スペキュラ AA を維持できる。
- 履歴色と同じフローで前回の分散を補間してから RMS を比較する。差が大きいと履歴を弱め、
  両方で安定して分散が大きいときは履歴を増やす。動きが速い場合や 5×5 の対数 RGB 差の
  符号が揃う場合は現在の色を優先する。明暗が混在するときは動きによる抑制を緩める。
  係数は映像用の経験値。反射・屈折の先にある面の分散や物体 ID は追跡しない。
- `-Exr -SpecularMotion` を併用すると、次節の経路追跡を追加する。法線分散のガイドとは独立に使用できる。
- PNG と MP4 は確認用の SDR。EXR の値には影響しない。
  後処理が終わるまで一時的に 16 バイト × 幅 × 高さ × 枚数の空き容量も必要。
  GPU の追加バッファは 16 バイト × 幅 × 高さ。高解像度では GPU タイムアウトに注意。

### 鏡面・屈折経路の履歴判定（実験機能）

シーンの `camera.velocity` は任意のワールド空間の並進速度 [x,y,z]（m/s）。
例として `[0.06,0,0]` なら 24 fps で毎フレーム 2.5 mm ずつ位置と注視点を移動する。
連番の絶対フレーム番号から計算する。カメラは露光中固定。実際に生成した隣接フレームの
情報を用いるので、静止画 AOV 用の `previousCamera` を指定する必要はない。

```powershell
./tools/render_sequence.ps1 -Scene water_showcase -Width 384 -Height 216 -Frames 12 -Seed 17 -Samples 4 -Exr -SpecularMotion -OutDir captures/paths/input
./tools/render_sequence.ps1 -Scene water_showcase -Width 384 -Height 216 -Frames 12 -Seed 91 -Samples 96 -Exr -NoDenoise -FramesOnly -OutDir captures/paths/ref
python tools/compare_sequences.py captures/paths/input/raw captures/paths/ref/raw captures/paths/check --variance-dir captures/paths/input/normal_variance --motion-dir captures/paths/input/specular_motion
```

1. 画素中心からピンホール光線を 1 本追加する。海面を除き、粗さ 0.15 以下の金属
   (metal ≥ 0.8) または透過材で反射・屈折を繰り返す。全反射と Fresnel 反射率が
   0.5 を超える場合は反射を選ぶ。終点のワールド座標（空なら方向）と、通過面・入出・
   分岐・終点をまとめたキーを保存する。追加の GPU バッファと一時読み戻しは各 16 B/画素。
   1 フレーム 33,554,432 画素まで。サンプル数に依存しないが、追加の交差計算が必要。
2. 前フレームで同じ終点を探す。近傍の終点の微分から最小二乗で画素移動を解き、
   片側差分と近傍の初期値で境界を再試行する。各試行は最大 4 回、各軸 24 px 以内。
   経路不一致、特異な微分、過大な残差、往復ずれ 0.5 px 以上では履歴を破棄する。
3. `specular_motion/frame_NNNNNN.exr` の RGB は前位置 − 現位置の dx, dy（右下が正、px）と
   信頼度。−1 は従来の光学フロー、0 は再利用不可、正なら経路による再投影を使う。
   初回は蓄積しない。比較ツールの `spatial_path_temporal` は OIDN 後にこの判定を行う。
   法線分散がない場合は `--variance-dir` を省略する。

反射と透過の混在、被写界深度、法線マップ、粗い反射の確率分布は代表光線だけでは表現できない。
同じ材質のメッシュ三角形は同じ面とみなし、有限長のキーには衝突の可能性もある。
動く物体のローカル座標は保持しないため、動的な終点は取り違えや履歴破棄が生じうる。

### 反射と透過の履歴分離（実験機能）

`-Exr -SplitDielectric` で経路追跡を有効にし、最初の滑らかな誘電体面でガイドを
反射と透過に分ける。従来の `-SpecularMotion` 単独では代表経路を 1 本だけ使う。
どちらも `render_water_sequence.ps1` から利用可能。以下では同じシーンの
`camera.velocity` を必要に応じて [0.06,0,0] に設定し、未使用の出力先を指定する。

```powershell
$shot = @{ Scene='water_showcase'; Width=384; Height=216; Frames=12; Exr=$true }
./tools/render_sequence.ps1 @shot -Samples 8 -Seed 73 -SpecularMotion -OutDir captures/layers/single
./tools/render_sequence.ps1 @shot -Samples 8 -Seed 73 -SplitDielectric -OutDir captures/layers/split
./tools/render_sequence.ps1 @shot -Samples 96 -Seed 91 -NoDenoise -FramesOnly -OutDir captures/layers/ref
python tools/compare_dielectric.py captures/layers/single captures/layers/split captures/layers/ref
```

| 連番 | 内容 |
|---|---|
| `raw` | 分離前のシーンリニア RGB。光輸送の乱数系列は共通 |
| `reflection_raw`, `transmission_raw` | 最初の界面で反射したサンプルの寄与と残差。残差には霧、一次面の発光、背景、非対象物も含む |
| `reflection_motion`, `transmission_motion` | それぞれの前位置 − 現位置 (px) と経路の信頼度。符号は単一経路と同じ |
| `glass_id` | 透過可能な一次面と入出の識別子。0 は代替の光学フローを許可しない。メッシュは材質単位 |
| `reflection_filtered`, `transmission_filtered` | 各枝の時間蓄積結果。`denoised` はその線形和。いずれも `-NoDenoise` では省略 |

光輸送では確率的な Fresnel 分岐を維持し、反射の寄与も全サンプル数で割る。
ガイドのみ一次面で分岐を強制する。全反射時は透過を無効にする。二面目以降は
代表経路を追う。各層は前回の色・履歴・モーションを別に保持する。反射は幾何対応が
なければ履歴を捨てる。透過の幾何対応がない場合、光学フローの往復誤差が 0.5 px 未満で
補間に使う全画素が同じ一次面・同じ側なら、最大 0.6 の重みで透過履歴を使う。
この場合、透過先の同一性は保証できない。

空間処理は合成色に 1 回だけ適用し、7×7 のガウス近傍で HDR 外れ値の重みを下げた
反射寄与と総寄与の比を RGB 別に推定して再分配する。画素中心でガラスに当たらない
場所では全量を残差側に置く。細いハイライトや隣接する材質の境界で比率が偏りうる。
未処理層も残差計算の丸め誤差があり、合成色の基準には `raw` を使う。
GPU 読み戻しは 4 面で 64 B/画素（単一経路は 32 B/画素）。上限は 16,777,216 画素。
CPU の履歴、各層の EXR と処理中の全フレームの一時ファイルにも容量が必要。

比較は両方式の `raw` が一致することと層の和を検証する。現在の画素中心が対象の
ガラスを通る領域全体で、参照との差とその時間差分の絶対値を集計する。経路が不一致の
画素も含む。対数値はチャンネルごとに log(1 + max(0, x)) を使う。結果は分離側の
`comparison.json` に保存され、正の削減率は改善を表す。

### 反射・透過の分散とサンプル配分

`-Exr -DielectricSampling Adaptive` は `-SplitDielectric` を含む実験機能。
カメラサンプル数は画素ごとに `-Samples` で固定し、最初の滑らかな誘電体で選ぶ
枝の確率だけを変える。二面目以降、全反射、海面、粗い透過材は元の分岐のまま。
指定しない場合は以前と同じ動作で統計用メモリも追加しない。

| 指定値 | 選び方 |
|---|---|
| `Fresnel` | 通常の確率分岐と統計出力 |
| `Uniform` | 反射確率 0.5 で層化。奇数本のときは期待値で半々 |
| `Stratified` | 光線ごとの Fresnel 反射率を保ち、ブロック単位で層化 |
| `Adaptive` | 最初は Stratified と同じ。以後は完了したブロックの観測から確率を更新 |
| `Temporal` | Adaptive に加えて、前フレームで対応する面の近傍統計を最初のブロックから利用 |

ブロック長は 4, 4, 8, 16, 32, 64 の順で、残り本数で打ち切る。4 spp 以下では
フレーム内での配分更新はない。各ブロックで等間隔の乱数列に新しいランダムな回転を加える。
同じブロックの観測をそのブロック自身の配分に使わない。実測統計は画素・フレームごとに
初期化し、Temporal のみ過去の統計も配分の参考にする。

反射を R、透過を T とする。各枝の観測値は最初の分岐以降の条件付き輝度で、
大気の透過率を含み、最初の Fresnel 係数や選択確率による重みを掛ける前の値。
Welford 法で本数 n、平均 μ、偏差平方和 M2 を更新する。配分用には
両枝を合わせた平均の絶対値の 0.4 倍（下限 1e-6）を b として、
各枝の分散を `(M2 + 2 b² + 0.04 n μ²) / (max(n−1,0) + 2)` で近似する。
少数標本向けの経験的な補正で、出力する標本分散とは異なる。

補正後の標準偏差の比 k = σR / σT を [0.25,4] に制限し、光線ごとの反射率 F から
選択確率 `q = F k / (F k + 1 − F)` を求める。両枝とも 2 本未満なら k = 1。
確率は 24 bit の乱数格子に合わせ、0 と 1 を避ける。選択後の寄与に反射なら F/q、
透過なら (1−F)/(1−q) を掛ける。界面より手前の放射、空気遠近や霧は補正の対象外。
配分でパス長が変わるため同じ spp でも計算時間は一致しない。

`reflection_stats/` と `transmission_stats/` の RGB は順に標本分散 M2/(n−1)、
本数、分散の有効フラグ（2 本以上なら 1）。0 本・1 本での分散欄の 0 は欠測値。
画素境界や全反射では本数の和が spp より小さくなる。統計用に GPU と一時読み戻しで
各 16 B/画素を追加し、合計は各 80 B/画素。上限は 13,421,772 画素。

```powershell
$shot = @{ Scene='water_showcase'; Width=384; Height=216; Frames=12; Exr=$true }
foreach ($mode in 'Fresnel','Uniform','Stratified','Adaptive') {
  ./tools/render_sequence.ps1 @shot -Samples 16 -Seed 43 -DielectricSampling $mode -OutDir "captures/budget/$mode"
}
./tools/render_sequence.ps1 @shot -Samples 96 -Seed 91 -NoDenoise -FramesOnly -OutDir captures/budget/ref
python tools/compare_branch_sampling.py captures/budget/ref captures/budget/Fresnel captures/budget/Uniform captures/budget/Stratified captures/budget/Adaptive --out captures/budget/results.json
```

比較対象の未処理画像自体が変わるので、同一入力の履歴比較とは別のスクリプトを使う。
ガラスの画素中心マスクで線形・対数 RGB の画像誤差と時間差分誤差を測り、先頭の方式を
基準に削減率を出す。反射本数のヒストグラムだけは全サンプルが対象面に当たった画素に限る。
参照も有限サンプルなので強い光点の影響を確認し、複数の乱数系列で評価する。

#### Temporal の統計履歴

`-Exr -DielectricSampling Temporal` は DX12 と Vulkan の連番用の実験設定。
上の比較でモードに Temporal を加え、比較時は Adaptive を先頭の基準方式にする。
サンプル配分は GPU 上で行い、`-NoDenoise` でも有効。既定の方式は変わらない。

画素中心の一次面を前カメラに投影し、投影点の周囲 3×3 画素を調べる。一次面と
入出が同じで、距離差が 0.5 mm と距離の 1.5% の大きい方以下なら、さらに反射と
透過の経路タグを別々に照合する。経路タグは 16 bit のハッシュなので衝突しうる。
メッシュでは同じ材質を同一面と扱う。一次面上の再投影では終点自体の移動は表せず、
反射像の移動や境界の模様をサンプルのばらつきとして数える可能性がある。

平均の差を含む偏差平方和の合併式で各枝を集計する。2 本未満の履歴は使わず、
それ以外は標本分散を保ったまま換算本数を最大 6 本に制限して現在の観測と合併する。
この合併値を使うのは次の選択確率だけ。色の加算や補正係数は従来と同じで、保存するのは
そのフレームの実測だけ。分割出力では冒頭の履歴が空になるため、連続出力と結果が変わりうる。
連番開始時は StartFrame に関係なく履歴を初期化する。

GPU 常駐の履歴は交互に使う 2 面で計 32 B/画素。各枝の本数は 8 bit、条件付き輝度の
平均と標準偏差はそれぞれ 12 bit の対数表現。識別子、距離、経路タグは各 16 bit。
1 面の診断出力を加えて GPU は計 128 B/画素、読み戻しは 96 B/画素。最大 8,388,608 画素。
`branch_prior/` の EXR は R が一致した前フレームの反射本数、G が透過本数
（ともに換算前）、B が最初のブロックで使った倍率 k。初回は (0, 0, 1)。
比較の `local_valid_rt`、`previous_valid_rt`、`either_valid_rt` は初回を除くガラス領域で、
現在・過去・いずれかに 2 本以上の観測がある割合を [反射, 透過] で示す。

### 画素ごとのサンプル配分

`-Exr -AdaptivePixels -Samples 8` で、画面の**平均**を 8 spp に保ちながら画素ごとの
本数を変える。指定範囲は 4～127。静止画にも利用でき、`-DielectricSampling Temporal`
などの枝別配分と併用可能。指定しない場合は従来の固定 spp。

```powershell
$shot = @{ Scene='water_showcase'; Width=384; Height=216; Frames=12; Exr=$true }
./tools/render_sequence.ps1 @shot -Samples 8 -Seed 73 -DielectricSampling Temporal -OutDir captures/work/fixed
./tools/render_sequence.ps1 @shot -Samples 8 -Seed 73 -DielectricSampling Temporal -AdaptivePixels -OutDir captures/work/adaptive
./tools/render_sequence.ps1 @shot -Samples 96 -Seed 91 -NoDenoise -FramesOnly -OutDir captures/work/reference
python tools/compare_pixel_budget.py captures/work/fixed captures/work/adaptive captures/work/reference
```

1. 目標平均を N とし、各画素で K = clamp(floor(N/4), 2, 4) 本を先行描画する。
   各サンプルの輝度 Y から log₂(1+max(Y,0)) の標本標準偏差 s を計算し、
   64s/(s+0.15) を整数に丸める。これは明るい外れ値への集中を抑える経験的な指標。
2. 中央に重み 4、上下左右に各 1 を与えて平滑化する。画面を走査順に最大 16 区間に
   等分し、各区間の同じオフセットの画素で予算を共有する。端の短い区間にも対応。
   各画素の最低本数を予約し、残りを重みの累積比で配分する。共通の丸め位置を使った
   隣接する累積本数の差を取るので、合計は各組で N × 画素数となる。
3. 追加本数だけを描画する。先行分と追加分は別の乱数系列で、それぞれ露光区間全体を
   層化する。先行平均の重みは K/N、追加平均の重みは 1−K/N。実際の本数で先行平均の
   重みを変えると、先行値に依存した配分によって偏りが生じうる。反射層と法線分散も
   同じ比で合成する。枝の統計には両パスの観測を含む。Temporal の履歴更新は最後に 1 回。

`pixel_budget/frame_NNNNNN.exr` は RGB 順に実際の総本数、先行分の対数輝度の標本標準偏差、
先行本数を記録する。各フレームで合計・上限・先行パスの完了を検証する。比較結果は
適応側の `pixel_comparison.json` に出力する。固定・適応の順に出力間隔も記録する。
異なるデバイスで指標の浮動小数点丸めが変わる場合があるため、本数は R を参照する。

GPU は先行指標と診断出力に各 16 B/画素を追加し、一時読み戻しは 16 B/画素増える。
Temporal 併用時は合計 160 B/画素の GPU 領域、112 B/画素の一時読み戻しを使い、
1 枚は最大 6,710,886 画素。総カメラサンプル数には先行分も含む。光子パスは 1 回。
処理時間は経路長、分岐、ガイド計算、追加描画とメモリ転送にも依存する。先行分で見落とした
微小光源や同じ組に集中する高分散画素には十分な追加配分ができない場合がある。

## 任意シーンの比較実験

`tools/render_sequence.ps1` は scenes 内の名前または JSON ファイルのパスを受け取る。
既存の `render_water_sequence.ps1` はコップを既定にした互換入口。
シーンに `textureAtlas` を置く場合は色・法線・粗さの順で JSON 相対の 3 パスを指定する。
`-Atlas` で上書きできる。従来の単一アトラス仕様で、材質ごとの別アトラスには未対応。

```powershell
./tools/render_sequence.ps1 -Scene scenes/sss_demo.json -Seed 17 -Exr -FramesOnly -Frames 4 -OutDir captures/sss-run
./tools/run_render_experiment.ps1 -Scene gltf_still_life -Samples 8 -ReferenceSamples 64 -Frames 4 -OutDir captures/mesh-study
python tools/compare_sequences.py captures/mesh-study/input/raw captures/mesh-study/reference/raw captures/mesh-study/recheck --no-oidn

# 同じ入力から従来の履歴判定と法線分散付きの判定を比較する
./tools/render_sequence.ps1 -Scene water_showcase -Frames 24 -Samples 4 -Seed 17 -Exr -OutDir captures/guide/input
./tools/render_sequence.ps1 -Scene water_showcase -Frames 24 -Samples 64 -Seed 43 -Exr -NoDenoise -NoVarianceHistory -FramesOnly -OutDir captures/guide/ref
python tools/compare_sequences.py captures/guide/input/raw captures/guide/ref/raw captures/guide/check --variance-dir captures/guide/input/normal_variance
python -m unittest discover -s tests -p '*_test.py'
```

実験は同じ時刻・解像度で独立した乱数系列の入力と高サンプル参照を作る。
出力先は毎回新規フォルダを使う。各 run.json にシード、バックエンド、描画条件、入力のハッシュを記録する。
renderProcessMs は起動・コンパイル・ウォームアップ・読出しを含むプロセスの経過時間で、GPU 単体の計測値ではない。
scene.json は設定の控えで、外部アセットは元の位置に必要。時間で変化するのはシェーダーが対応する要素に限る。

比較は 1 組の EXR を再利用する。raw は入力、temporal は時間処理のみ、spatial は OIDN のみ、
spatial_temporal は両者の併用。OIDN なしなら最初の 2 条件で比較する。
report/metrics.csv はフレーム別、summary.json は平均、comparison.png は最終フレームの表示用比較。
比較対象は同じ色空間と単位の RGB EXR（frame_000000.exr 形式、連続番号）にそろえる。

- linear_mae は線形 RGB の平均絶対誤差。強い輝点の影響を受ける。
- log_mae は各チャンネルを log(1 + max(x,0)) に変換した後の平均絶対誤差。
- delta_log_mae は対数変換後の隣接フレーム差を参照側の差と比較する。初回は集計しない。
  残像だけを分離する指標ではない。高サンプル参照にもノイズが残るため、複数シードと目視で確認する。

## 発光球の直接照明を比較する

```powershell
./tools/run_light_study.ps1 -Scene sphere_lights -OutDir captures/light-study
python tools/compare_integrators.py captures/light-study
python -m unittest discover -s tests -p '*_test.py'
```

既定で 320×180、4 フレーム。8 spp の入力をシード 17 と 43 で対にし、別シード 91 の
96 spp MIS を共通参照にする。metrics.csv はシード別の誤差と RGB 平均、描画プロセスの時間。
comparison.png は最初のシードの最終フレーム。測定はデノイズ前のシーンリニア EXR で行う。
参照自体の偏りはこの比較から検出できない。独立した数式のテストは球を正面から見る
ランバート面に対して、放射輝度 1、反射率 1 で出射放射輝度 (半径 / 距離)² を確認する。

`render_sequence.ps1 -Integrator bsdf` は発光球への直接サンプルを省き、通常の反射レイが
光源に当たった寄与を使う。`-Integrator mis` は球の見かけの円錐から球ごとに 1 方向を選び、
反射方向との競合を power heuristic で調整する。いずれも拡散と GGX の混合 PDF を使う。
太陽円盤、点光源、フォトンマップはこの切替の対象外。球の内側、透過・散乱を挟む
経路には球への直接サンプルを使わない。最後の反射では継続レイがないため直接サンプルの重みを 1 にする。

影レイが増えるため、同じ spp でも処理量は異なる。球数が多いシーンでは光源選択も要検討。
既存シーンも乱数の整数精度、反射方向の符号、反射率の RGB 評価が変わり、旧版と画素単位で一致しない。

## 発光メッシュと環境光の MIS

```powershell
./tools/run_light_study.ps1 -Scene mesh_lights -OutDir captures/mesh-study-lights
./tools/run_light_study.ps1 -Scene environment_lights -OutDir captures/env-study
./tools/run_light_study.ps1 -Scene sky_lights -OutDir captures/sky-study
./tools/render_sequence.ps1 -Scene mixed_lights -Integrator mis -Exr -Frames 4
```

`tools/make_light_fixtures.py` は検証用の glTF パネルと数値で定義した HDR 照明を再生成する。
実行には Python と NumPy、HDR/EXR の読込には OpenCV が必要。シーン変更時は gen_scene.ps1 で
HLSL とバイナリを一緒に更新する。render_sequence.ps1 は毎回両方を生成する。

- glTF の発光面には材質の emission と emissionStrength を使う。ワールド座標の三角形の面積と
  放射輝度の輝度成分の積で重み付けし、全発光メッシュから 1 サンプルを取る。
  発光は両面。幾何法線で面積密度を立体角密度に変換する。定数発光では面内一様。
- 材質に `"emissionMap": "assets/emission_test.hdr"` を指定すると、線形 RGB を emission と
  emissionStrength に乗算する。シーン相対の HDR/EXR は線形、PNG/JPEG は sRGB として読み、α は無視する。
  UV は反復し、glTF の TEXCOORD_0（必須）、球は緯度経度、その他は主軸投影を参照する。
  球の直接光は従来の方向分布で発光色を評価する。メッシュでは各三角形を等面積の 16 区画に分け、
  各 4 点の推定輝度に画像平均の 2% を加えて選ぶ。実際の放射輝度は交点で評価し、MIS の両経路で
  同じ区画確率を使う。細い模様の推定には誤差が残る。画像は同一パスごとに 12 バイト/画素、
  区画表は 64 バイト/三角形。例は `scenes/textured_lights.json`。
- `environment.map` に JSON 相対のシーンリニア RGB の .hdr または .exr を指定すると、
  背景と反射に緯度経度マップを使う。上端が +Y、横中央が +X、右へ +Z。
  画素内は一定の放射輝度として扱う。画素の立体角と輝度から行と列の累積分布を作る。
  既存の大気パラメータは引き続き必要。太陽の直接光や大気遠近は別項のため、
  マップに太陽を含む場合は sun ライトの重複に注意。例では sunIntensity を 0 にしている。
- マップがない場合、`environment.importanceSampling: true` で全天一様と太陽方向の
  円錐（半頂角約 11.5°）を半々にする実験が可能。太陽円盤は既存の直接光側で扱う。
  sky_lights の 8 spp では誤差がやや増えたので既定は無効。
- `-Integrator bsdf` は球、メッシュ、環境の直接サンプルをまとめて無効にする。
  個別の効果は上記の独立シーンで比較する。屈折や散乱をまたいだ発光には直接サンプルの重みを掛けない。

三角形レコードの material.yz に累積確率と面積密度を格納する。環境表は BVH ノード列の
末尾に RGB と PDF、列 CDF、行 CDF の順で単精度で追加する。SLM1 ヘッダーは格納数、GEN_BVH_NODE_COUNT は実ノード数。
20WH+4H バイトで全表の末尾を 48 バイト境界にそろえる。2048×1024 の環境表は従来の 96 MiB から約 40 MiB。
旧レイアウトのバイナリはシェーダーと一緒に再生成する。浮動小数点の累積分布で幅が
ゼロに丸まった区間は直接選べないため、反射側の重みも丸めた後の確率から計算する。

### 発光模様のフィルタと時間方向の検証

シーン直下の `emissionFilter` は `trilinear`（既定）、`bilinear`、`nearest` から選択する。
旧出力との比較には `nearest` を使う。バイリニアはテクセル中心を基準に線形 RGB を補間する。
トライリニアは面積平均で各辺を半分（端数切り捨て、最小 1）にした MIP を 1×1 まで格納し、
カメラから直接見える面の画素幅に応じて隣接レベルを混ぜる。正方形の大きな画像で約 33%、
1 画素幅の帯では最大約 100% の追加容量が必要。複数材質で同じ画像を参照しても格納は一度。

メッシュは幾何面上の UV 勾配、球は緯度経度の勾配、平面は主軸投影を使う。
フォトンは基底レベルで評価する。
トライリニア時はシーン直下の `emissionRayCone`（既定 true）で二次レイのフィルタを切り替える。
false なら一次レイだけを縮小し、二次レイは基底レベルを補間する。
フレーム履歴は使わない。既存の時間デノイズとは独立している。

`python tools/study_emission_filter.py captures/pan-test` で新規フォルダに 3 方式の
4 フレームずつを出力する（任意で `--vulkan`）。横移動中のカメラで幅 1 テクセルの交互縞を撮り、
320×180、4 spp、デノイズ前の線形 EXR のパネル内部 x=[80,240), y=[20,34) を比較する。
`metrics.json` の mean は平均 RGB、temporal_mae は隣接フレームの平均絶対差。
平均が一定に見えるべき縞に限った試験で、動く被写体一般の誤差尺度には使えない。

### 鏡とガラスを経由する発光模様

トライリニアかつ Ray Cone 有効時、シーン直下の `emissionAnisotropy` は既定で true。
画面の横と縦それぞれについてレイの位置差と方向差を符号付きで持つ。交点の接平面に移し、
球の半径や三角形の補間法線から法線の変化を求めて、反射則と屈折則を一次微分する。
これにより焦点の前後で位置差が縮小し、符号を変えて広がる。発光面上でテクセル座標の
2×2 ヤコビ行列から主軸を求め、短軸幅と最大 8 点の制限で MIP を選び長軸方向に積分する。
細い縞の位相による明滅を抑えるため、長軸幅に応じた最大 2 テクセルの下限も設ける。
縮小画像は従来と共用する。追加コストは経路状態、微分計算、最大 8 回のトライリニア評価。

滑らかな球と頂点法線のあるメッシュに加え、海面とアトラス法線の変化も追跡する。
絞りの有限開口は微分しない。臨界角付近や輪郭、UV の継ぎ目では精度が落ちる。
この計算は発光模様のフィルタ幅に使う。床に投影されるコースティクスの光量は変えない。

`emissionAnisotropy: false` で従来の円形近似に戻せる。
この場合はレイの直径 w と単位距離あたりの広がり s を追跡し、距離 t の先で w+ts を UV 空間へ投影する。
平面反射・全反射は広がりを保つ。屈折時は入射面内の近似で k=cosθt/cosθi を 1/8～8 に制限し、
直径を k 倍、広がりを η/k 倍する（η は入射側と出射側の屈折率の比）。透過する箱は内側からの
出射交点も使う。曲率による集光や異方性、被写界深度の厳密な微分は含まない。

不透明面では粗さ 0.1～0.3 の間で広がりと直径を滑らかにゼロに近づける。これは広い反射分布での
過剰なぼけを避ける経験則。直接サンプルと BSDF ヒットで同じ投影方法を使い、SSS 後は追跡を止める。

`python tools/study_ray_cone.py captures/cone-test`（任意で `--vulkan`）で固定カメラの鏡と
ガラス板を 320×180、8 spp、8 フレームずつ比較する。生 EXR 内の縞の平均と隣接フレームの
平均絶対差を記録する。暗帯の境界は測定対象外。揺れが半分未満、平均の変化が 2% 以内という
判定はこのテスト画像専用。物体の移動や輪郭のアンチエイリアスは評価していない。

`python tools/study_ellipse.py captures/ellipse-test`（任意で `--vulkan`）で球レンズと
平面の発光パターンを撮影する。円形と楕円は 8 spp × 4 フレーム、参照は別シードの
基底レベル補間 128 spp × 4 フレーム。焦点付近の赤、球の外側にある緑と青の縞を分け、
時間平均画像と参照の絶対差、隣接フレームの絶対差を線形 RGB で記録する。

### 海面と法線マップの微分

シーン直下の `emissionNormalDerivatives` は既定で true。楕円フィルタが有効なときに使う。
false で海面と法線マップの微分を無効にし、同じ発光模様で比較できる。

- 海面の交点差は通常は水平面、`displacedSwells` では形状を動かす長波 2 成分の接平面で求める。
  各画面軸の両端で同じシャッター時刻の海面法線を評価し、位相のゆがみや距離減衰を含む差を取る。
  交点探索は追加しない。微分対象の交点につき海面法線の評価が最大 4 回増える。
- 材質の `textureMaps` に `normal` を含め、正の `textureScale` を指定する。
  UV と補間法線を画素の両端へ進め、接線基底を作り直した後のワールド法線を比較する。
  アトラスの縦境界では法線層内の上下端を混ぜる。透過材質も視線経路で法線マップを評価し、
  摂動で入射側が逆転するときは元の法線に戻す。フォトンの法線処理は従来通り。
- 中心差分は画素内の変化を一次で近似する。画素内に複数周期が入ると差が相殺されることがあり、
  法線分布全体の積分や法線マップ自体のアンチエイリアスは別途必要。

`python tools/study_normal_derivatives.py captures/normal-test`（任意で `--vulkan`）は左に
変位する海、右に法線マップ付き金属を置く。240×136、4 フレーム、シャッター角 0 度。
8 spp の各方式と独立シードの基底レベル補間 128 spp の生 EXR を同時刻で比較する。
`mae` は平均絶対誤差、`delta_mae` はフレーム間の変化量と参照の変化量の平均絶対差。
参照にもサンプリング誤差が残る。

### スペキュラアンチエイリアシング

海面かアトラス法線のあるシーンでは、ルートの `"specularAA": true` が既定。
`false` は従来の点サンプルと距離減衰での比較用。発光テクスチャの有無には依存しない。
C++ 側のアップロードも変更したので、初回は `./build.ps1` でビルドする。

#### 法線マップ

`tools/render_sequence.ps1` は生成シェーダーの指定に合わせ、3 層アトラスに
`--normal-mips` を付ける。直接 EXE を呼ぶ場合はこのフラグを渡す。
色・法線・粗さの順に並べた従来の RGBA8 を読み、基底画像は変更しない。
上位 MIP は法線統計専用で、通常の色 MIP としては使えない。上位段がない場合は基底法線を使う。

1. 接線空間の単位法線を面積平均し、平均ベクトル m を次段に渡す。奇数寸法は重なり面積で加重する。
   アップロード時のみ方向と RMS 値 sqrt(max(0,1−|m|²)) を RGBA8 に量子化する。
   アトラスの各上位段では先頭の法線画像分だけが有効。横 512、縦 512 の 3 層なら
   基底 3 MiB に上位段が約 1 MiB 増える。アラインメントや一時領域を含まない論理容量。
2. 画素の楕円を UV 空間へ投影する。長軸 2 テクセル以下は元の法線、2～4 の区間は連続的に
   統計値へ移行する。長軸方向に最大 4 点、隣接 MIP を補間。縦境界は同じ層の中で折り返す。
   タップ間では平均ベクトルを再構成して加算する。段内のハードウェア補間には量子化と補間の誤差がある。
3. 法線の分散 v を小角の等方傾斜分散として近似し、上限を 0.25 とする。
   材質の roughness を r とすると、反射の提案分布と遮蔽項には (r⁴+v)^(1/4) を 1 以下にして使う。
   粗さマップも先に適用する。直接光と BSDF の MIS は同一の評価と実際に使った提案 PDF を共有する。
   通常の透過材質では GGX 法線サンプルの幅を補正する。AOV 12 は適用後の粗さを確認できる。

#### 海面

波ごとの位相の画素内変化を、波向き・位相ワープの微分・交点差から求める。
画面の各軸で大きい方の周波数に対し、0.25～0.75 周期/画素で振幅ゲイン g を 1 から 0 へ下げる。
勾配振幅 A、距離ゲイン f、波向き d のとき、新たな共分散は
`0.5 A² f² (1−g²) d dᵀ`。距離減衰で既に粗さに入った部分は足し直さない。
太陽の反射にはこの共分散を接平面へ射影して使う。視線側か光源側が地平線をまたぎうる場合は
元の波へ連続的に戻す。白波の被覆、反射・屈折レイ、媒質の判定は元の波を使う。
海面の AOV 12 は太陽反射に使う幅の代表値で、異方性の方向は表さない。

等方 GGX の幅 α は傾斜の標準偏差ではない。反射分布の評価では GGX の傾斜密度を
ガウス分布の正の混合として近似し、各成分に未解像の共分散を加える。
指数分布を 0、0.1、0.55、1.9、∞ で分割し区間ごとの確率と条件付き平均で 4 成分にする。
分散が小さいときは元の GGX に戻す。有限個の成分では裾に誤差が残り、特に斜入射や
多峰性の強い法線分布では明るさが完全には一致しない。海面の波の相関や、
法線マップの方向別共分散、フォトンの再分配は計算しない。

#### 再現テスト

```powershell
cmake --build build --config Release --target normal_mips_test
./build/Release/normal_mips_test.exe
python -m unittest discover -s tests -p '*_test.py'
python tools/study_specular_aa.py captures/aa-far --frames 8 --seeds 17 43 73 --reference-seeds 91 107 127 149 157 181 211 257 --check
python tools/study_specular_aa.py captures/aa-near --near --check
python tools/study_specular_aa.py captures/aa-vk --vulkan --check
```

出力先は未使用のディレクトリを指定する。左は金属 (x=15～104)、右は海面 (x=135～224)、
どちらも y=18～117。240×136、24 fps、白波なし、シャッター角 0 度、4 spp の線形 EXR を使う。
参照は AA 無効で独立シードごとに 128 spp。複数指定時は同じ時刻の EXR だけを平均する。
`mae` は画像誤差、`delta_mae` はフレーム間の変化と参照の変化の差、`mean_bias_percent` は
参照に対する平均 RGB のずれ。乱数ごとに測定してから平均する。チェックの閾値はこのパターン専用。
`run.json` の `renderProcessMs` は起動とコンパイルを含む。複数フレーム時の
`rawOutputIntervalMs` は先頭と末尾のファイル更新時刻から求める平均出力間隔。
GPU 読み戻しとディスク出力を含み、EXR 変換は含まない。GPU 単体の時間は測定していない。

任意のシーンでは、同じ親フォルダーに `off`、`on`、`reference` の名前で線形連番を出力する。
off と on は同じ seed・spp、reference は AA 無効、別 seed、高い spp にする。
デノイズの設定も揃える。両コマンドとも参照には未処理の EXR を使う。

```powershell
python tools/compare_specular_aa.py captures/aaFilm
python tools/compare_specular_aa.py captures/aaFilm --denoised
```

水辺のコップの例では DX12、768×432、24 fps、24 枚、4 spp（seed 17）、参照 64 spp（seed 91）で、
画面全体の線形 RGB の MAE が 1.24%、時間差分の MAE が 1.56% 減った。
デノイズ後は MAE が 1.37% 増え、時間差分の MAE は 0.009% 減った。
単一シードで参照にもノイズが残る。局所パターンの改善率を画面全体やデノイズ後に当てはめない。

### Temporal pixel budgets

Use `-Exr -Samples 8 -TemporalPixels` in render_sequence.ps1 or render_water_sequence.ps1.
This enables AdaptivePixels and remains independent of -DielectricSampling Temporal.
The first frame of every run starts cold, including a nonzero StartFrame.
Two alternating GPU score banks add 16 bytes/pixel over AdaptivePixels and one
central primary intersection per pixel. The RGB budget EXR still contains actual
spp, current pilot log-luminance standard deviation and pilot count.

Reproject the central hit to the previous camera (direction only for sky).
Reject offscreen and different object IDs. Multiply linear confidence ramps for
depth disagreement (3%, floor 0.001) and log-mean disagreement (0.18 plus the
sum of standard deviations capped at 1). Blend the previous filtered variance
with weight 0.8 times confidence before spatial scoring. Depth, log mean and
filtered standard deviation are stored in half precision. The original integer
allocation and estimator weights apply. No radiance is copied by this pass.
Primary geometry does not track independent object motion or virtual images
through glass. Use the spatial option as a control.

Run `./tools/benchmark_pixel_history.ps1` to render spatial, temporal and
independent 64 spp reference sequences. Override -Scenes with scene names or
JSON paths, e.g. `-Scenes budget_parallax,environment_lights`. The first shot
uses a translating camera, foreground bars and a textured emitter. The second
keeps the camera fixed. For existing runs use
`python tools/compare_pixel_budget.py --temporal spatial temporal reference`.
In temporal/pixel_comparison.json, output_ms lists spatial then temporal raw
output intervals including readback and I/O. budget_changes measures absolute
spp changes at fixed screen coordinates, including real motion. Compare the
reference-relative delta_linear_mae separately to assess image flicker.
[CC0 gallery and marble bust benchmark scenes](../scenes/assets/cc0/README.md)

## Repeated comparisons and surface guides

Run from the repository root with the Release executable and OIDN installed.

    python tools/fetch_cc0.py
    ./tools/benchmark_surface_guides.ps1 -Seed 73 -PrimaryMotion -Export

The default four scenes cover static environment lighting, foreground occlusion,
a moving view through arches and a marble bust. Override -Scenes to select one
or more scene names. Each comparison renders one 8 spp input and two independent
128 spp fixed-budget references. -Export keeps the replay EXRs in analysis.
For an existing experiment, use an unused output directory and run

    python tools/compare_surface_guides.py input refA refB replay --export

The replay uses identical raw RGB for all methods. Color is the original OIDN
HDR pass. Surface uses the cleanAux option with primary albedo and world-space
normals. Blend averages the two in linear light before the temporal pass. Each
method owns independent history. Primary, when available, uses the same blend
with camera reprojection. The summary reports positive percentage reductions for
blend relative to color and primary relative to blend. It also includes per-frame
metrics and CPU wall time for the two spatial filters including initial setup.
The first filter also pays device startup. Timing is not isolated GPU time.

MAE compares to the mean of the two references. Delta MAE measures the change
of the signed residual between adjacent frames at fixed pixel coordinates.
Cross MSE averages (image - A) * (image - B), also applied to temporal differences.
Under independent unbiased reference noise the extra variance term cancels in
expectation. Finite estimates can be negative. Correlated seeds or systematic
reference bias invalidate that interpretation. Never clip the products.
The ordinary comparison excludes split dielectric, normal variance and specular
path histories. The runner disables normal variance history to isolate the test.

### Runtime choices

* -OidnGuides requires -Exr. Two float4 readback planes cost 32 additional bytes
  per pixel. The RGB EXRs albedo and normal store path averages, zero on misses.
  The normal length can fall below one at mixed coverage. These are first hits,
  not guides to refracted images. Clean auxiliary inputs are an approximation
  at noisy silhouettes. -NoDenoise exports guides without running OIDN.
  The blend costs two filter executions per frame. Fixed-size CPU buffers are
  reused for a sequence, and each result is copied before reuse.
* -PrimaryMotion requires -Exr and occupies the same 16-byte plane as
  -SpecularMotion, so select one. One extra pinhole intersection at frame center
  supplies distance and previous pixel position. The depth EXR uses meters
  along the ray and -1 for sky. The primary_motion RGB channels store previous
  minus current pixel coordinates and confidence. The initial frame starts cold.
  The bilinear taps must provide over 75% weighted depth support, with tolerance
  max(1 mm, 2.5% of expected distance). Sky follows rotation only. This is for
  static geometry viewed by moving cameras. Independent object motion, depth of
  field, changing reflections and refraction can invalidate the correspondence.
  The primary path keeps ordinary history weights and bypasses optical flow.
* Benchmark runners share only the unmodified generated shader and binary
  within one scene. Per-run macros and seeds are appended to separate copies.
  Changes to scene inputs, glTF external buffers, maps or generation scripts
  invalidate the batch. run.json records scenePreparationMs and reusedScene.
  No cache persists across invocations. DX12 grid readback staging is reused
  within one process after synchronous copy completion.

### Replay and review

For the combined portrait and the four controlled scenes, one command writes
a comparison per scene. Run the second command to package the exported frames
in a portable offline HTML file (PNG data embedded in index.html).

    ./tools/benchmark_surface_guides.ps1 -Scenes cc0_portrait,cc0_gallery,cc0_bust,budget_parallax,environment_lights -Seed 101 -PrimaryMotion -Export -OutDir captures/guideRun
    python tools/surface_report.py captures/guideRun

The page reuses the render preview exposure from each scene. Select either
method, scrub the boundary, and play at the source rate or in slow motion.
The standalone comparison.png in each analysis folder uses a fixed Reinhard
curve for quick inspection. Neither display transform affects HDR metrics.

To compare a finished surface-guided sequence against color-only OIDN with
optical flow, reuse the same raw frame files. The crop uses source pixels
(x, y, width, height). The output file must not already exist.

    python tools/preview_surface_guides.py captures/portraitMotion captures/portraitMotion/comparison.mp4 --crop 120 40 640 600 --speed 0.5

### CUDA denoising

EXR sequences use -OidnDevice auto by default. OIDN selects CUDA when detected
and CPU otherwise. An OIDN runtime failure in auto mode retries the frame on
CPU and stays there. Use -OidnDevice cpu for CPU comparisons or -OidnDevice
cuda to require CUDA. sequence.json records the final device (none for bypass).
The spatial filters share CUDA buffers including one color upload per frame.
Their outputs return to host memory for blending and temporal processing.
CPU and GPU floating-point outputs can differ. CUDA is independent of DX12
or Vulkan. -NoDenoise still bypasses filtering.

    python tools/benchmark_oidn.py captures/portraitMotion --frames 12

Requires a CUDA-capable OIDN install and linear EXRs with albedo, normal and
primary_motion. The median excludes the first frame and disk I/O. Spatial time
includes CPU/GPU copies. The benchmark compares against CPU output, not ground truth.

Sphere emitter visibility skips the triangle BVH when the selected analytic
light already lost. Any nearer triangle then blocks that specific direct path.
Shadow queries that need only a binary answer can stop at the first eligible
occluder. Full camera and bounce rays still use nearest-hit traversal.

### CUDA primary temporal filtering

    ./tools/build_temporal_cuda.ps1
    ./tools/render_sequence.ps1 -Scene cc0_portrait -Exr -PrimaryMotion -OidnGuides -TemporalPixels -Samples 16
    python tools/benchmark_temporal_cuda.py captures/portraitMotion --frames 48

The build step is optional. Eligible runs build the DLL under build/temporal
when missing or stale. Requires Windows x64, Visual Studio C++ tools, CUDA
nvcc supporting compute_75 PTX and a compatible NVIDIA driver.

- -TemporalDevice auto uses resident CUDA with CUDA OIDN on primary motion clips without
  normal variance history. CPU fallback preserves the last completed image.
- cuda requires GPU history. The resident primary-only path uploads half precision guides.
- cuda-float requires CUDA and transfers full precision guides.
- cpu keeps CPU history independently of -OidnDevice.

Optical flow estimation remains on CPU. See below for CUDA branch and variance filtering.
The kernel fuses spatial blending, 32-phase bilinear reprojection, log-color
confidence and local 3x3 history clamping. Two float32 history buffers alternate.
Frame zero skips history. CPU code computes depth confidence, handles EXR I/O
and receives the finished RGB. The motion upload replaces one RGB download,
so full precision guided filtering has unchanged total steady-state traffic.
Without guides CUDA history adds a motion upload to the original single RGB
download. sequence.json records final devices and explicit OIDN transfer bytes,
excluding renderer readback and internal driver activity. Benchmark medians
exclude frame zero, disk I/O, rendering and motion generation.

### CUDA reflection, transmission and variance history

    ./tools/render_sequence.ps1 -Scene water_showcase -Exr -DielectricSampling Temporal -OidnGuides -TemporalDevice cuda -FramesOnly
    python tools/benchmark_glass_cuda.py captures/cudaGlass

Use the actual output folder in the second command. Auto selects the CUDA field
kernel for split dielectric, path-guided or variance-guided sequences when CUDA
OIDN is available. Both cuda and cuda-float use full precision on these paths.
Force -TemporalDevice cpu to compare. Missing CUDA support falls back in auto.
The fast resident primary path above still applies without variance history.

The two branches use independent device buffers for unfiltered and filtered
history. Transmission checks all glass IDs in its fallback footprint; reflection
only accepts valid reflected paths. Both share the current and previous variance
images but sample them at their own coordinates. The first pass writes a signed
log residual and reprojection state. The second applies a 5x5 coherence test,
RMS variance change, confidence, 3x3 clamp and history blend. Branches reuse
the same scratch storage sequentially. Frame zero starts cold.

In the hybrid benchmark (-GlassFlow cpu), branch partition, endpoint inversion,
Farneback flow and final addition run on CPU. This adds transfers relative to CPU history. The benchmark includes
partition, flow, transfers, history and addition, excluding frame zero, disk
I/O, spatial OIDN and rendering. Errors compare the same float32 layers, not
a high-spp reference. Check the individual branch errors as well as their sum.


### CUDA glass processing

For split dielectric sequences with CUDA history, -GlassFlow auto uses CUDA
when available. Use -GlassFlow cuda to require it or -GlassFlow cpu for the
previous Farneback path. CUDA keeps the spatial result on device for partition,
bidirectional pyramidal Lucas-Kanade flow on log luminance, separate histories
and final HDR addition. Endpoint inversion and ID guide preparation still run
on CPU. Flow fills gaps in transmission motion and can change highlight
tracking. Compare against a high-sample reference before switching a shot.
-CombinedOnly skips the two filtered branch exports. Raw layers and guides
are unaffected.

Run `python tools/benchmark_glass_pipeline.py captures/glassResident --reference captures/specMotion/glassRef`
with aligned input and reference directories. Times include spatial filtering
and temporal processing, taking the median after frame zero. Explicit OIDN
buffer transfers include frame zero. Counts exclude renderer readback,
internal driver traffic and disk I/O. Timings exclude guide preparation.

### Moving-camera glass scenes

Use neon_arcade for saturated emissive edges seen through a glass slab and
sphere over a polished floor. Use prism_gallery for architectural occlusion
and a curved lens against repeating arches (uses scenes/assets/cc0/gallery.gltf).
Both cameras travel horizontally. For a 12-frame preview run in PowerShell

    foreach ($scene in 'neon_arcade','prism_gallery') {
        ./tools/render_sequence.ps1 -Scene $scene -Width 384 -Height 216 -Frames 12 -Samples 8 -Seed 73 -Exr -OidnGuides -TemporalPixels -DielectricSampling Temporal -TemporalDevice cuda -GlassFlow cuda -OutDir "captures/$scene-preview"
    }

### Outdoor camera studies

[CC0 assets and regeneration](../scenes/assets/cc0/README.md#outdoor-cc0-scenes).
cc0_forest tests layered occlusion, cc0_city tests street depth and reflections,
and cc0_taxi tests a close view of painted metal. Run a short CUDA preview with

    foreach ($scene in 'cc0_forest','cc0_city','cc0_taxi') {
        ./tools/render_sequence.ps1 -Scene $scene -Width 384 -Height 216 -Frames 12 -Samples 8 -Exr -OidnGuides -TemporalPixels -PrimaryMotion -TemporalDevice cuda -OutDir "captures/$scene-outdoor"
    }

### Surface layers

For opaque materials, all four optional factors are in [0,1].

* leafTransmission splits Lambertian energy between front and back hemispheres.
  Sun and point lights evaluate the back side explicitly. Indirect transmission
  uses a cosine sample on the back hemisphere. Sun shadows through foliage use
  a straight tinted visibility approximation. A closed tree crown therefore
  behaves like multiple sheets. This is not a volume or a measured leaf model.
* clearcoat blends in a GGX dielectric layer (F0 0.04). clearcoatRoughness
  defaults to 0.12 and is clamped to at least 0.065. Incident and exit Fresnel
  transmission attenuate the base. Both GGX proposals enter the MIS PDF.
* wetness replaces the coat with a water layer (F0 0.0204). Fixed world XZ
  noise modulates coverage and roughness and darkens the substrate. Intended
  for horizontal roads, without physical puddle depth or fluid motion.

The outdoor generator assigns these factors to the foliage, yellow paint and
road. To compare one effect, copy the scene alongside the original and set its
factor to zero, keeping the camera, seed, frame count and sampling settings.

### Static glTF 2.0 and GLB material import

Install trimesh, numpy, scipy and Pillow. The sequence tool accepts a local
model directly. It stores the generated editable scene, geometry and textures
in the import subdirectory of the new output directory. For example

    python tools/make_pbr_sample.py captures/inlay.glb
    ./tools/render_sequence.ps1 -Scene captures/inlay.glb -Exr -PrimaryMotion -OidnGuides -Frames 12 -OutDir captures/inlay-preview

For repeated experiments, convert once and use the generated JSON. Keep
external buffers and images in the model directory or its subdirectories.

    python tools/import_gltf.py build/kaykit/car_taxi.gltf captures/taxi-import
    ./tools/render_sequence.ps1 -Scene captures/taxi-import/car_taxi.json -Exr -PrimaryMotion -OidnGuides -Frames 12

The KayKit input above comes from running make_outdoors.py. Existing
outdoor JSONs retain their artistic palette. Reimport the source glTF to
use its original maps. The optional importer argument --colors 8 selects
the old face palette approximation, without GPU material maps.

The importer bakes static triangle instances, preserves TEXCOORD_0 and
generates a preview camera. The GPU reads RGBA8 tiles at ray hits, with
separate mip rectangles and repeat, mirror or clamp per axis. Do not combine
this atlas with the legacy -Atlas option. Mip selection uses an elliptical
ray footprint with up to eight samples by default. The gltfMaps array indexes textures in the following order.
A value of -1 leaves the corresponding factor alone.

| Slot | Meaning | Channels |
|---|---|---|
| 0 | Base color, decoded before filtering | sRGB RGB |
| 1 | Tangent-space normal with normalScale | linear RGB |
| 2 | Roughness and metallic factors | G and B |
| 3 | Occlusion of ambient light with occlusionStrength | R |
| 4, 5 | Clearcoat weight and roughness | R and G respectively |
| 6 | Dielectric transmission | R |
| 7 | Diffuse transmission | A |

The normal frame uses triangle UV derivatives and mirrored UV handedness,
not authored vertex tangents. Filtered normal length estimates unresolved
variance for roughness and history. Shared ORM images with identical sampler
settings reuse a single sample. Emissive textures use the existing light
table and emitter sampling path. Occlusion does not darken direct light.
Transmission uses the renderer's glass threshold and approximations. Mesh
shadow classification still uses material factors. Only static, uncompressed
triangles with untransformed TEXCOORD_0 are supported. Separate coat normals,
alpha blending, animation, skins, source cameras and lights are unsupported.
Missing external base images fall back to factors with a warning.

### Alpha masks and anisotropic filtering

Static glTF MASK materials use baseColorFactor.a (alphaFactor, default 1)
times the original base color texture alpha. Values below alphaCutoff
(default 0.5) are rejected during triangle traversal, including any-hit
shadows. Equality passes. Use the GPU importer for textured masks.
Primary rays and pinhole motion anchors use filtered coverage. Secondary
and shadow rays retain the original level-zero test. BLEND remains opaque
with a warning.

Set maxAnisotropy at the scene root to an integer from 1 to 16. At 1 the
major axis determines the isotropic mip. Larger caps allow multiple samples
along that axis, using the minor axis for mip selection and widening the
filter when the cap is reached. This applies to glTF surface maps and
primary mask tests. The emission sampler has its own filtering.
Compare cc0_city with maxAnisotropy 1 and 8 at the same resolution and
seed. In cc0_forest set understory.alphaCutoff to 0 for solid cards or
understory.alphaFactor to 0 with cutoff 0.5 to hide the cards entirely.

### Foliage coverage and temporal AA

    ./tools/render_sequence.ps1 -Scene cc0_forest -Exr -OidnGuides -Frames 24 -Samples 8 -OutDir captures/forest-preview

Reimport old glTF assets to bake the new alpha levels. The coverage target
is the level-zero fraction passing the effective cutoff (cutoff divided by
the material alpha factor). Each mip has an independent 8-bit histogram
fit, without feeding its correction into coarser levels. Material cutoffs
participate in atlas deduplication. Rebuild after changing the effective
cutoff. Equal values and small mips cannot guarantee exact coverage.
alphaMaxLod stops the alpha test before the pass rate deviates by more
than a quarter of the smaller class. This bound is for texel centers,
not the filtered silhouette. The RGB mip chain remains independent.

Scene options for A/B tests

* alphaCoverageMips (default true) selects anisotropic camera mask tests.
  alphaFilterWidth scales the footprint (default 0.5, range greater than
  zero up to 4). A smaller value keeps more detail at risk of aliasing.
* foliageTAA (default true for scenes with masks) applies a rotated R2
  subpixel sequence to camera rays, indexed by absolute frame and sample.
  It affects the whole frame. Denoised EXR runs select primary motion
  automatically if the guide plane is available and no specular motion
  was requested. Pass -PrimaryMotion:$false to opt out of that guide.
  Each primary mask flag travels in the sign of expected previous depth
  for positive-depth hits. Decoded depth EXRs retain the usual convention.
  Bilinear taps that switch between foliage and background contribute
  zero support. Same-class leaf taps use a 4.5% depth tolerance instead
  of 2.5%. CUDA and CPU filtering use the resulting confidence unchanged.
  Meshes with procedural wind also reproject their deformed positions.
* Set both options false and pass -PrimaryMotion for the legacy camera
  sampling and history baseline. Compare using the same shutter, camera,
  sample count and seed. Measure changes of the error against an independent
  high-spp reference, since camera motion also changes the image.

### Animated foliage and deformation motion

    ./tools/render_sequence.ps1 -Scene cc0_forest -Frames 48 -Samples 8 -Width 512 -Height 288 -Exr -OidnGuides -OutDir captures/wind-study

The forest generator sets the following scene property.

    "wind": {"direction":[1,0.34], "frequency":0.78, "wavelength":5.8}

Direction is a nonzero XZ vector. Frequency is in Hz, wavelength in meters.
Set enabled to false to freeze geometry in the rest pose. On non-emissive
mesh materials set windAmplitude to the horizontal displacement bound in
meters. By default the bending weight ramps quadratically from windBase
(world Y, default 0) to windBase + windHeight (default height 1 m).
Alternatively set windUseUV to true for leaf cards with glTF V=1 at the root
and V=0 at the tip. A card moves as a pair of triangles. Painted leaves on
one card share this deformation. Consistent weights across shared vertices
are required to avoid cracks. This procedural wave model does not simulate
elasticity, collision or skeletal animation.

The scene compiler expands triangle bounds before BVH construction. At every
shutter sample the GPU evaluates deformed positions for ray intersections,
shadows, texture footprints and normals. Large amplitudes can increase BVH
overlap and ray cost. At shutter center, primary motion projects the current
hit barycentrics on the previous triangle through the previous camera. Depth
and cutout history checks remain active. Reflected and transmitted path guides
use rest positions for moving endpoints. Similar-depth overlapping foliage,
moving shadow patterns and missing surfaces remain difficult cases.

For a controlled comparison keep the wind enabled and set wind.motionVectors
to false in the baseline JSON. Render both clips with -Exr -PrimaryMotion
-OidnGuides and identical frame range, camera, seed and samples. Use a
third clip with a different seed, higher samples and -NoDenoise for reference.

    python tools/compare_wind.py captures/baseline captures/tracked captures/reference

The comparison requires identical raw candidate frames. It reports linear
RGB errors and frame differences of those errors. Moving pixels have a motion
vector difference above 0.1 pixel. Moving edges additionally require mean
absolute reference albedo change above 0.025. The lag proxy projects the error
onto the previous minus current reference color, keeping positive values.
It can also respond to spatial blur and reference noise.

### Comparing indirect lighting and render cost

render_sequence.ps1 accepts -LightingMode balanced (default), pruned or
legacy. The last two use the same sampling stream. In pruned and balanced
the scene generator checks every resolved material for transmission.
If none can cause the dielectric event required for a caustic deposit,
the photon shader returns immediately and the surface shader omits the
grid gather. The dispatch, grid allocation and backend clear still exist.
With no transmissive foliage either, a sun shadow query can stop on the
first blocker. Glass and water retain the caustic pass.

Balanced also distributes the first diffuse direction using an independently
digitally shifted 2D Sobol sequence per pixel and frame. A Fresnel and albedo
estimate determines the opaque diffuse/specular sampling probability, with
the same probability used in both MIS directions. Coated surfaces, foliage
and pure metals retain their previous lobe selection. In scenes without
dielectrics, broad uncoated secondary bounces sample the sun disk once
instead of four times. This can increase noise inside soft shadows. The
last bounce evaluates lighting without sampling an unused continuation.

-IndirectOnly is a diagnostic for surfaces without dielectric or subsurface
paths. It records direct lighting evaluated after the first bounce and
emission or environment reached after at least two bounces. It excludes
primary fog and aerial in-scattering. Compare raw EXR values before OIDN.
For example, run from the repository root with new output directories

    foreach ($mode in 'legacy','pruned','balanced') {
        ./tools/render_sequence.ps1 -Scene cc0_gallery -LightingMode $mode -IndirectOnly -Width 256 -Height 144 -Frames 6 -FramesOnly -Samples 8 -Seed 43 -Exr -NoDenoise -OutDir "captures/indirect-$mode"
    }
    ./tools/render_sequence.ps1 -Scene cc0_gallery -LightingMode pruned -IndirectOnly -Width 256 -Height 144 -Frames 6 -FramesOnly -Samples 96 -Seed 91 -Exr -NoDenoise -OutDir captures/indirect-reference
    python tools/compare_lighting.py captures/indirect-reference captures/indirect-legacy captures/indirect-pruned captures/indirect-balanced

For full images omit -IndirectOnly in every run. log_mae uses log1p on
each nonnegative RGB channel, and delta_log_mae measures frame differences
of that residual. rawOutputIntervalMs is the wall interval between raw
outputs after frame zero, including readback and file writes. It is not a
GPU timer. renderProcessMs includes startup and shader compilation, excluding
the later EXR conversion and denoising. Short runs can be startup dominated.

## 多数の点光源と DXR

```powershell
./tools/render_sequence.ps1 -Scene many_lights -Width 512 -Height 288 -Frames 18 -Samples 16 -Seed 43 -Exr -OidnGuides -PrimaryMotion -TemporalDevice cuda -Dxr -RestirDI -RestirCandidates 16 -OutDir captures/gallery-di
python tools/check_restir.py captures/gallery-check --dxr
```

出力先には新しいディレクトリを指定する。比較用スクリプトは Release ビルドを使い、デノイズ前の EXR で全灯評価との平均のずれ、点光源が一つのときの誤差、DXR 指定時の交差判定の差を検査する。run.json の rawOutputIntervalMs は連続ファイルの更新時刻から求めるため、GPU 単体の時間とは区別する。

- **-Dxr** は DX12、DXR Tier 1.1、Shader Model 6.5 が必要。静的メッシュから BLAS と TLAS を一度構築し、RayQuery で交差候補を取得する。アルファマスクと透過材の影の扱いはシェーダーで判定する。球・平面・海などの解析形状は既存の交差判定を使う。風による頂点変形には未対応。省略時はソフトウェア BVH を使う。
- **-RestirDI** は DX12 と Vulkan の EXR 連番で使える。点光源・発光三角形・HDR 環境マップのうち存在する種類を等確率で選ぶ。静的な不透明シーンで -Integrator mis と balanced または pruned を選ぶ。表面下散乱と風による変形は対象外。太陽、アンビエント、発光球、解析的な大気は従来の経路を使う。省略時は全点光源と従来の MIS を評価する。
- 発光三角形と環境マップの候補は乱数シードから再現する。入力の CDF とメッシュを連番中は固定する。移動先では同じ面内位置または環境方向に対して、立体角密度と BSDF の MIS 重みを再計算する。発光テクスチャは最終交点の Ray Cone でフィルタリングする。
- **-RestirCandidates** は 1〜32、既定値は 8。空いているフォトンパスで画素中心から候補を層化抽出し、前のカメラに再投影して深度・法線・材質が合う履歴を最大 4 世代分の新規候補数に制限して合流する。履歴は GPU 上で 2 面、合計 64 バイト/画素。連番開始時にリセットし、分割レンダーの境界では引き継がない。
- 一次交点ではサンプルごとの新規候補と、中心および近傍 3 画素の代表を再評価する。二次以降は新規候補だけを使う。既定では代表を選んでから影を 1 回だけ調べる。
- **-RestirVisibility** を追加すると一次交点で新規候補を代表 1 個に絞った後、中心と近傍を含めた最大 5 個の代表について遮蔽を調べてから合流する。選択済みの可視 RGB を使い、最後の再トレースを省く。履歴生成と二次以降は遮蔽前の輝度で選ぶ。遮蔽物が少ない場合は余分な影レイの負担が大きい。
- 比較用の occluded_lights は 16 灯、2 枚の発光パネル、環境マップ、遮光板、移動カメラを含む。上記の check_restir.py はこのシーンの 96 spp MIS を基準に、4 spp で遮蔽判定の有無による log(1+RGB) の RMSE を比較する。

### Light BVH と可視性キャッシュ

```powershell
./tools/render_sequence.ps1 -Scene many_lights -Width 512 -Height 288 -Frames 18 -Samples 4 -Seed 43 -Exr -Dxr -RestirDI -LightBVH -VisibilityCache -RestirCandidates 4 -OidnGuides -PrimaryMotion -OutDir captures/gallery-tree
```

- **-LightBVH** は点光源と発光三角形を種類ごとに重心の分布が最も広い軸で二分する。葉が N 個の木は 2N−1 節点、1 節点 48 バイト。既存のバイナリの末尾に追加し、GPU 上では左右の光量、距離、受光面の向きから枝を選ぶ。枝の確率は 0.025〜0.975 に制限する。発光三角形の面内分布と MIS は維持し、元の三角形の確率を枝の確率の積で割って補正する。環境マップには方向別の CDF を使い続ける。環境マップしかない場合は -LightBVH を外す。
- **-VisibilityCache** は -RestirVisibility に優先する。画素中心の代表を毎フレーム調べ、正規化重みの符号に判定を格納する。前フレームの符号は引き継がない。深度・法線・材質の検査を通った同一フレームの代表で寄与がゼロだったものは、選択時の重要度を 0.08 倍にする。新規・再利用を別々に抽選し、それぞれの当選者を実際の受光点から調べて候補数で加重平均する。再利用できないときは新規のみ。履歴バッファの容量は従来どおり 64 バイト/画素。
- **-DiRayCounts** は固定サンプルで -Exr -NoDenoise -FramesOnly と併用する診断モード。raw EXR の RGB に順に ReSTIR DI 本体の影レイ数（全バウンス合計）、事前判定の影レイ数、同一フレームのキャッシュ参照数を画素ごとに出力する。通常画像と別の出力先を指定する。R+G を画素平均すると 1 画素の全カメラサンプルに対する影レイ数になる。太陽・発光球や経路継続のレイは含まない。処理時間は診断を外した実行から取る。
- 比較する際は従来の -RestirVisibility、-LightBVH 単独追加、-VisibilityCache への切り替え、両者併用を同一シードで評価する。候補数を増やすほど木の走査が増えるため、64 灯の many_lights ではまず 4 候補から試す。影レイ数削減の比較基準は最大 5 本の代表を検査する -RestirVisibility。最後の 1 本だけを検査する既定の -RestirDI より影レイ数は増え得る。

## ReSTIR GI による拡散間接光の再利用

```powershell
./tools/render_sequence.ps1 -Scene many_lights -Width 512 -Height 288 -Frames 24 -Samples 4 -Seed 43 -Exr -Dxr -RestirDI -LightBVH -VisibilityCache -RestirCandidates 4 -RestirGI -GiNeighbors 4 -NoDenoise -OutDir captures/gallery-gi
python tools/check_restir_gi.py captures/gi-regression --dxr
```

**-RestirGI** は既存のカメラ経路から一次交点の拡散成分と二次交点以降の寄与を取り出す。一次交点の直接光、一次から発光面・空に直接届いた成分、一次の鏡面反射は元の経路で評価する。粗さ 0.4 以上で金属度 0.05 未満、コート、葉の透過、発光のない面同士が再利用の対象。二次交点から戻る放射輝度の方向依存を無視する近似を使う。

- 現フレームの対象寄与を合計し、輝度に比例して代表を選ぶ。対象外の二次交点やミスも対象積分のゼロ標本として数える。前フレームへの再投影では材質、法線、接平面からのずれ、距離を調べる。接続先の幾何法線と距離から立体角の変換係数を計算し、0.5〜2 の外やかすめ角を棄却する。短い区間の影レイで遮蔽を確認する。
- 時間履歴の重みは最大で現在の標本数の 3 倍。**-GiNeighbors** は前フレームの再投影位置の周辺から追加で読む代表数で、0〜8、既定値は 4。0 は時間再利用のみ。近傍からの寄与は表示にだけ使う。履歴の循環による相関と、再接続できない経路の棄却による偏りは残り得る。
- EXR 連番、固定サンプルまたは -IndirectBudget、balanced または pruned、静的な不透明シーンに対応。カメラ移動、DXR、Vulkan、ReSTIR DI、デノイザーと併用できる。風変形・表面下散乱・誘電体の分岐・-AdaptivePixels には未対応。開始フレームでは履歴を読まない。分割出力時は各区間の先頭で履歴がリセットされる。
- 1 画素 4 個の uint4 を 2 面、計 128 バイト/画素を GPU に追加する。1920×1080 で約 253 MiB。現在のバッファ上限では 3840×2160 の GI 連番は出力できない。接続検査は画素ごとに最大 1 + GiNeighbors 本。新規パス数は維持する。
- 回帰テストは cc0_gallery の移動カメラで間接光のみを出力し、別シードの 96 spp 基準と 4 spp の 3 方式を比較する。初回の一致を確認し、残りのフレームで log(1+RGB) の誤差とそのフレーム差分の RMS を測る。Vulkan では --dxr を --vulkan に置き換える。

## GPU Path Guiding

```powershell
./tools/render_sequence.ps1 -Scene cc0_gallery -Width 512 -Height 288 -Frames 24 -Samples 4 -Seed 43 -Exr -Dxr -IndirectOnly -PathGuiding -NoDenoise -OutDir captures/guided-gallery
python tools/check_path_guiding.py captures/guiding-check --dxr
```

- **-PathGuiding** で GPU 上の方向分布を有効にする。静的な不透明シーン、固定 spp または -IndirectBudget、EXR、balanced または pruned を使用する。風変形、変位した波、表面下散乱、誘電体分岐は対象外。DX12、DXR、Vulkan に対応し、ReSTIR DI・GI と併用できる。上の例は間接光の測定用。通常の映像では -IndirectOnly を外す。
- **-GuideCellSize** は空間セルの一辺（シーン単位、既定 0.75、範囲 0.01〜100）。位置と法線をハッシュし、最初の 2 交点にそれぞれ 16,384 セルを割り当てる。小さすぎると標本が不足し、大きすぎると異なる遮蔽条件が混ざる。ハッシュ衝突でも向きの提案が混ざり得る。GPU 上の学習用と描画用の合計は通常 9 MiB、細分化時は 14 MiB。
- **-GuideStrength** は誘導分布を混ぜる上限（既定 0.65、範囲 0〜0.9）。セル内の有効標本数が 16 以下なら余弦分布を使う。粗さ 0.32 以上、金属度 0.5 以下で葉の透過とクリアコートのない面の拡散方向を誘導する。方位角 8 分割、sin²θ 4 分割のヒストグラムから方向を生成し、混合 PDF を経路継続と光源サンプリングの MIS で共有する。
- 連番開始時に既存のウォームアップ描画を独立した乱数列で学習に使う。各フレームの描画中は分布を固定し、次の描画前に更新する。学習値だけを 64 で制限して 1/1024 刻みの整数で加算する。1 フレーム 1 セルあたり先着 32,768 標本を上限とし、上限に達すると GPU の実行順が学習結果に影響し得る。学習履歴は分割レンダーごとにリセットする。
- 回帰テストはデノイズと ReSTIR を外し、別シードの 96 spp を基準として 4 spp の間接光を測定する。初回からの誘導、強度ゼロでの一致、平均 RGB のずれ、対数 RGB の RMSE と誤差のフレーム差分を確認する。Vulkan の場合は --dxr を --vulkan に変更する。

### 方向分布の細分化と間接光の分散配分

```powershell
./tools/render_sequence.ps1 -Scene many_lights -Width 512 -Height 288 -Frames 24 -Samples 4 -Seed 43 -Exr -Dxr -RestirDI -LightBVH -VisibilityCache -RestirCandidates 4 -RestirGI -RefineGuide -IndirectBudget -OidnGuides -PrimaryMotion -TemporalDevice cuda -OutDir captures/guide-adaptive
python tools/check_path_guiding.py captures/guide-regression --dxr
```

両スイッチは独立して使え、いずれも -PathGuiding を有効にする。

- **-RefineGuide** は方位角の四半分ごとに、最も戻り光の多い区画を最大 1 個選ぶ。32 標本以上で全体の質量の 4% 以上ある親だけが対象。親を変更したら子の履歴を消す。方位角と sin²θ を 2 分割ずつして最大 44 個の末端を持つ。子の有効標本数が 24 以下なら一様に戻す。標本数と分布の集中度で混合量を調整し、親の総確率を維持する。低標本数での半径方向の平滑化と長めの履歴も含む。誘導強度ゼロで従来の余弦分布に戻せる。
- **-IndirectBudget** は平均 2〜127 spp。前フレームの間接光の log(1+RGB) の分散を再投影し、深度と物体 ID の合う近傍から標準偏差を推定する。直接光・一次から直接見える発光面・空・ReSTIR GI の履歴合成は統計に入れない。連番先頭はウォームアップの独立したサンプルを使う。異なる場所の最大 4 画素を組にし、推定誤差の大きい画素へ小さい画素から同数だけ移す。移動量の上限は平均の半分を切り捨てた値と 128−平均の小さい方。各フレームの合計本数は幅×高さ×平均と一致する。1 spp では全画素に 1 本を残すため細分化だけを使う。
- -AdaptivePixels、-TemporalPixels、-DiRayCounts との同時使用は不可。分散配分には履歴・スコア各 16 バイト/画素と読み戻し用 16 バイト/画素が追加される。フル HD では GPU 側の格納領域が約 95 MiB 増える。pixel_budget の EXR は R が本数、G が配分用の標準偏差（無効時ゼロ）、B が現フレームの先行サンプル数（常にゼロ）。再投影の交差判定、分布の更新、読み戻しが加わるので、同じ本数でも実行時間は異なる。
- check_path_guiding.py は独立した 96 spp の参照画像を使い、低 spp の間接光で、従来の誘導と細分化・分散配分の併用を比較する。2 spp と 4 spp の全フレームの本数、明るさのずれ、空間・時間方向の RMSE、強度ゼロの一致を検査する。固定配分との比較には compare_pixel_budget.py も使用できる。

### RGB 分散と経路再生の実験

`-RgbGuiding` と `-RestirPT` はどちらも PathGuiding を有効にする。静的な不透明シーンの EXR 連番用。両方とも既定ではオフ。

- RGB 誘導は空間セルで log(1+RGB) の一次・二次モーメントを減衰集計する。各色の標準偏差の比と均等重みを半々で混ぜ、方向ごとに重み付き RMS を学習する。色の共分散は推定しない。学習値の上限は 64。通常の二つのバンクに合計 2 MiB と、学習サンプルあたり最大 6 回のアトミック加算が増える。
- PT は乱数再生型の試作。新規経路から間接光の最大色成分を使った正のスコア t = 1 + peak/(0.1+peak) で代表を選び、乱数シード、初回拡散の Sobol 座標、補正係数 Σt/(M t) を保存する。選択確率を補正した各代表を 1 本として新規経路と平均する。カメラは現在画素の先頭サンプルを使う。前フレームへの再投影、物体 ID、法線と位置の検査を通った経路だけを最初から追跡し直し、間接光だけを合成する。経路頂点の再接続や複数世代の再帰的な再利用は行わない。輪郭では先頭サンプルへの依存に注意。
- 学習による相関を避けるため、前フレームの更新前の誘導分布を別に保存する。再生分は学習・分散推定・デノイズ用ガイドに含めない。追加メモリは 96 バイト/画素と誘導分布 1 バンク。ReSTIR GI と DiRayCounts は併用不可。新規 spp と pixel_budget の本数に加えて、再投影先 1 本と -PtNeighbors 0〜4 本（既定 1）の追跡が生じる。先頭フレームには再生がない。

比較には次の設定から末尾のスイッチを -PathGuiding、-RgbGuiding、-RgbGuiding -RestirPT に変えて別フォルダへ出力する。独立参照は -Samples 64 -Seed 91 とし、誘導を外す。

~~~powershell
./tools/render_sequence.ps1 -Scene many_lights -Width 256 -Height 144 -Frames 12 -Samples 2 -Seed 43 -Exr -NoDenoise -FramesOnly -Dxr -IndirectOnly -RestirDI -LightBVH -VisibilityCache -RestirCandidates 4 -OutDir captures/pt-test -RgbGuiding -RestirPT
python tools/check_restir_pt.py captures/pg-mref captures/refine-lum2 captures/refine-rgb2 captures/refine-freeze
~~~

log(1+RGB) の参照誤差から各画素の三成分平均を引いた残差と、その隣接フレーム差の RMS を測る。知覚色差や動き補償後の指標ではない。12 枚で 2 spp の従来誘導は 0.05306 / 0.07476、RGB 単独は 0.05316 / 0.07483、併用は 0.04579 / 0.06094。4 spp の従来誘導は 0.04363 / 0.06166。新規 2 本と再生最大 2 本では、4 本を新規に追跡した場合より色誤差が大きい。出力間隔には読み戻しとファイル出力が含まれ、GPU 単体の速度比較には使えない。

### PT の途中再接続

`-PtReconnect` は -RestirPT を有効にし、乱数再生を一次面から二次面への再接続に置き換える。-PtNeighbors は前フレームの再投影先に加える上下左右の画素数（0〜4、既定 1）。履歴には新規の経路だけを保存する。-RestirGI とは排他で、同じ 8 面のバッファ（128 バイト/画素）を使い、乱数再生用の誘導分布のコピーは不要になる。

粗い非金属・不透明の二面を対象とし、受光点で GGX を含む BSDF、余弦、霧の透過率を再評価する。二次面の幾何法線と距離で立体角を変換し、接続区間を遮蔽検査する。その先の多重反射を含む寄与は RGB ベクトル長に比例して代表を選び、選択確率を補正する。対象外の経路は新規計算に残す。接続位置は固定で、任意の深さや鏡面連鎖を探索しない。二次面の出射方向依存、遮蔽の変化、極端なヤコビアンの棄却による偏りが残る。動く照明の検証には乱数再生と比較すること。

上記の many_lights 2 spp 条件で -RgbGuiding に各モードを追加する。-PtRayCounts を加えた別の実行は、線形 RGB を主パスの traceBounded 呼び出し数（R 新規、G 再生、B 再接続）に置き換える。固定 spp、-FramesOnly -NoDenoise 専用。先頭フレームを除き、DI 前処理や後処理を含まない。下表の色と時間の RMS は先頭を含む 12 フレームから求めた。

| モード | 色 RMS | 時間 RMS | 参照からの平均値のずれ | 判定数/画素 |
|---|---:|---:|---:|---:|
| -RestirPT | 0.04579 | 0.06094 | -0.002% | 82.64 |
| -PtReconnect | 0.04402 | 0.05652 | -0.344% | 71.61 |
| -PtReconnect -PtNeighbors 4 | 0.03794 | 0.04920 | -0.558% | 74.01 |

~~~powershell
python tools/check_restir_pt.py captures/pg-mref captures/refine-lum2 captures/refine-rgb2 captures/refine-rcn --queries captures/refine-rpq captures/refine-rcnq
~~~

### 再接続の信頼度と履歴の重複除外

- `-PtConfidence` は -PtReconnect を有効にする。法線差、面からのずれ、距離、立体角変換の倍率と方向変化に応じて、候補の寄与と正規化用の本数を同じ比率で弱める。遮蔽された候補もゼロ寄与として数える。信頼度は幾何に基づく近似で、確率的な不偏性を保証しない。
- `-PtFilter` は上記を含む。再接続が使った前フレームの画素をマスクし、同じ画素の新規経路を再び加算しない。前フレームの再投影先を中心に四隅を除く 5×5 の範囲で、材質、位置、法線、アルベドが近い画素の新規経路だけを混ぜる。中央はさらに古い履歴も利用する。空間平均や再接続結果を蓄積しない。履歴の重みは減衰させ、新規本数の最大 5 倍に制限する。画素単位の重複除外であり経路間の共分散を直接推定しない。動く照明には残像の可能性がある。
- 追加の交差判定はない。履歴は新規と過去を分けて 2 バンク合計 64 バイト/画素（フル HD で約 127 MiB）。履歴読み出しと演算の時間は別途必要。フィルターは間接光にのみ適用され、raw EXR はフィルター適用後の値になる。分散推定、誘導学習、直接光には戻さない。

many_lights、近傍 4、間接光のみ、外部デノイズなしで比較。輪郭の指標は各フレームの参照 log(1+RGB) 勾配強度の上位 5% で水平・垂直の勾配誤差を集計した RMS。時間 RMS は動き補償なしの参照誤差の差分。2 spp で信頼度のみの場合は色 0.03790、時間 0.04904。3×3 の試作では 0.03200、0.03979。最終版は近傍を広げて下記の値を得た。

| spp | 条件 | 色 RMS | 時間 RMS | 輪郭 RMS | 平均値のずれ |
|---|---|---:|---:|---:|---:|
| 1 | 再接続 | 0.04323 | 0.05485 | 0.17774 | -1.324% |
| 1 | PtFilter | 0.03380 | 0.04087 | 0.15344 | -0.669% |
| 2 | 再接続 | 0.03793 | 0.04920 | 0.16415 | -0.558% |
| 2 | PtFilter | 0.02944 | 0.03687 | 0.14707 | -0.244% |

~~~powershell
./tools/render_sequence.ps1 -Scene many_lights -Width 256 -Height 144 -Frames 12 -Samples 2 -Seed 43 -Exr -NoDenoise -FramesOnly -Dxr -IndirectOnly -RestirDI -LightBVH -VisibilityCache -RestirCandidates 4 -OutDir captures/refine-wide2 -RgbGuiding -PtFilter -PtNeighbors 4
python tools/check_restir_pt.py --filter captures/pg-mref captures/refine-raw1 captures/refine-wide1
python tools/check_restir_pt.py --filter captures/pg-mref captures/refine-rcn captures/refine-wide2
~~~

### 低 spp の外れ値対策

すべて既定は 0（無効）。下記の数値は many_lights 用の試験値で、他シーンに共通の推奨値ではない。

- -SecondaryRoughness 0.25 は二次面以降の不透明 BSDF とコートの粗さに下限を設ける。反射の評価と方向サンプリングの両方に適用する。粗さ 0.65 の廊下では効果がない。
- -IndirectClamp 8 はスループットを掛けた後の間接光の各寄与を線形 RGB の最大成分で制限する。色の比を保ち、一次面の直接光や一次面から直接見える光源を除外する。経路全体の上限ではない。学習、再接続、raw EXR にも影響し、平均を暗くし得る。
- -FireflySigma 8 は EXR 保存後、OIDN 前に CPU で最大色成分の 5×5 中央値と局所偏差から孤立ピークを緩やかに制限する。値を大きくするほど弱くなる。周囲のピークとアルベド・法線を参照し、輪郭の処理を避ける。実際の孤立したハイライトも弱める可能性がある。OIDN ガイドを有効化し、分離した反射・透過には未対応。raw EXR はこの後処理の影響を受けない。

~~~powershell
./tools/render_sequence.ps1 -Scene many_lights -Width 512 -Height 288 -Frames 24 -Samples 2 -Seed 43 -Exr -FireflySigma 8 -PrimaryMotion -TemporalDevice cuda -Dxr -RestirDI -LightBVH -VisibilityCache -RestirCandidates 4 -PtFilter -RgbGuiding -PtNeighbors 4 -OutDir captures/ff-film -RefineGuide -IndirectBudget -IndirectClamp 8 -SecondaryRoughness 0.25
~~~

256×144、12 フレーム、固定 2 spp、間接光上限 8 の同一 EXR で、別シードの 64 spp 全体画像に対する max(R差,G差,B差) の 99.9 パーセンタイルは前処理なし 2.527、係数 8 で 2.348。平均 RGB は 0.23237 から 0.23202。最大値 37.224 は変わらない。参照にもノイズがあり、経路別の原因を特定する指標ではない。

### 画質優先の ReSTIR DI と外部参照

-StableDI は ReSTIR DI、Light BVH、VisibilityCache を有効にする。従来設定は変更しない。木の中心だけで過小評価しやすい細長い光源群に対して最近接距離を加味し、全葉一様の提案を 5% 混合する。分岐ごとに条件付き確率を計算し、実際の PMF で補正する。色の重要度には RGB ベクトル長を使う。保存・再利用する代表には本数比例の抽選を 8% 混ぜて補正する。入力倍率からの増幅は一回につき最大 12.5 倍で、多世代の絶対上限ではない。

一次面の新規候補は全候補に遮蔽検査を行い、層化平均を直接使う。履歴との混合率は元の 1/4。二次面以降は従来同様に代表だけを検査する。候補数を増やすほど一次面の負荷が増える。many_lights 256×144、2 spp、候補 4 の DI 単独診断では事前パス込みの DI 影レイが平均 8.28 から 13.25 本/画素に増えた。全体の処理時間を表す値ではない。

通常材質の間接光を含む全体画像、12 フレーム、固定 2 spp、クランプなし、外部デノイズなしで比較。独立した ShaderLab 64 spp 参照に対する最大成分差の 99.9 パーセンタイルは 2.542 → 2.419、99.99 は 7.702 → 6.881、最大は 33.92 → 20.39。試行ごとの最大値は不安定。光源選択と倍率補正だけの試作は最大値が 58.94 に増えた。最終版での改善には追加の影レイも寄与している。

~~~powershell
./tools/render_sequence.ps1 -Scene many_lights -Width 256 -Height 144 -Frames 12 -Samples 2 -Seed 43 -Exr -NoDenoise -FramesOnly -Dxr -RestirDI -LightBVH -VisibilityCache -RestirCandidates 4 -OutDir captures/di-stable -RgbGuiding -PtFilter -PtNeighbors 4 -StableDI
python tools/check_stable_di.py captures/ff-ref captures/ff-full captures/di-primary
python tools/check_stable_di.py captures/ff-ref captures/di-before1 captures/di-after1
~~~

Mitsuba 3.9.1 の CUDA path との比較は many_lights の先頭フレーム専用。隔離環境に mitsuba==3.9.1 と numpy を導入し、pwsh から既存の glTF 読み込み処理を呼ぶ。形状、64 灯、垂直画角を合わせる。Mitsuba はピンホール、静止時刻、広い矩形の床を使う。レイ原点の処理、ロシアンルーレット、カメラの開口、シャッターや大気は厳密には一致しない。通常の roughplastic は ShaderLab の加算型 GGX と光の配分が異なるため、数値比較は両側を Lambert 拡散に固定する。-DiffuseReference はこの診断用で不透明面の BSDF と方向選択を変更する。

~~~powershell
./tools/render_sequence.ps1 -Scene many_lights -Width 256 -Height 144 -Frames 1 -Samples 128 -Seed 43 -Exr -NoDenoise -FramesOnly -Dxr -RestirDI -LightBVH -VisibilityCache -RestirCandidates 4 -OutDir captures/diff-ref -DiffuseReference
./tools/render_sequence.ps1 -Scene many_lights -Width 256 -Height 144 -Frames 1 -Samples 2 -Seed 43 -Exr -NoDenoise -FramesOnly -Dxr -RestirDI -LightBVH -VisibilityCache -RestirCandidates 4 -OutDir captures/diff-base2 -DiffuseReference
./tools/render_sequence.ps1 -Scene many_lights -Width 256 -Height 144 -Frames 1 -Samples 2 -Seed 43 -Exr -NoDenoise -FramesOnly -Dxr -RestirDI -LightBVH -VisibilityCache -RestirCandidates 4 -OutDir captures/diff-stable2 -DiffuseReference -StableDI
captures/mi-env/Scripts/python tools/mitsuba_gallery.py captures/mi-two --spp 2 --diffuse
captures/mi-env/Scripts/python tools/mitsuba_gallery.py captures/mi-diff --spp 2048 --diffuse --compare captures/diff-base2/raw/frame_000000.exr captures/diff-stable2/raw/frame_000000.exr captures/mi-two/reference.exr captures/diff-ref/raw/frame_000000.exr
~~~

comparison.png は左から ShaderLab 従来 2 spp、StableDI 2 spp、Mitsuba 2 spp、ShaderLab 従来 128 spp、Mitsuba 2048 spp。表示だけ共通のガンマ変換を使う。高 spp の平均線形 RGB は 0.19919 と 0.19932。Mitsuba 2048 spp に対する ShaderLab 2 spp の log(1+RGB) RMSE は 0.10419 → 0.09912。Mitsuba の 2 spp にも大きな外れ値がある。同じ spp でも光源の評価数と影レイ数が異なるため、速度やレンダラー一般の優劣は判断できない。

### GGX の白色炉と多重散乱補償

`-BsdfMode legacy` が既定。single は分離型 Smith GGX、誘電体のフレネル（相対 IOR 1.5）、表面反射を差し引いて正規化した下地。multi はさらに方向別の不足分を使う相反な多重散乱近似を加える。金属の色には Schlick の平均フレネルに基づく幾何級数を使う。実際の微小面間の経路は追跡しない。拡散に近い補償項をサンプリングできるよう金属でも余弦提案を残す。方向表は python tools/ggx_energy.py で再生成する。33×33 の float4 で完全反射 GGX の方向別反射率、黒下地の誘電体の反射率、平均不足量、誘電体の平均反射率を保持する。粗さは α = rough²、横軸は視線余弦の平方根。数学的に積分が合うことと、補間・単精度・有限サンプルの誤差を分けて検査する。

対象は等方的な不透明ベース層。葉や透過面は従来式を使う。クリアコートの積層や法線分散による NDF の変化は表の積分に含まない。拡散だけを分離する RestirGI との同時使用には未対応。PtReconnect は現在の BSDF を再評価できる。DiffuseReference は別の比較用設定。

~~~powershell
./tools/render_sequence.ps1 -Scene many_lights -WhiteFurnace -Width 4096 -Height 80 -Frames 1 -Samples 128 -Exr -NoDenoise -FramesOnly -Dxr -OutDir captures/furnace-legacy -BsdfMode legacy
./tools/render_sequence.ps1 -Scene many_lights -WhiteFurnace -Width 4096 -Height 80 -Frames 1 -Samples 128 -Exr -NoDenoise -FramesOnly -Dxr -OutDir captures/furnace-final-single -BsdfMode single
./tools/render_sequence.ps1 -Scene many_lights -WhiteFurnace -Width 4096 -Height 80 -Frames 1 -Samples 128 -Exr -NoDenoise -FramesOnly -Dxr -OutDir captures/furnace-final-multi -BsdfMode multi
captures/mi-env/Scripts/python tools/check_ggx_energy.py captures/furnace-legacy captures/furnace-final-single captures/furnace-final-multi
./tools/render_sequence.ps1 -Scene ggx_sweep -Width 640 -Height 336 -Frames 1 -Samples 128 -Exr -NoDenoise -FramesOnly -OutDir captures/ggx-multi -BsdfMode multi
~~~

白色炉 EXR は 80 行。黒下地、白下地、完全反射金属、銅色、廊下の非金属の順。各 16 行は粗さ .25, .5, .65, 1、各 4 行は視線余弦 .1, .35, .7, 1。列平均が反射率。4096 列×128 サンプルで白い下地の従来最大は 1.30634。multi の白い下地と完全反射金属は 0.99874〜1.00122。粗さ 1、正面の完全反射金属の single は約 0.3069 で、解析値 1−ln(2) に近い。銅色は同じ条件で (0.288, 0.129, 0.043) から (0.851, 0.201, 0.053)。銅の測定光学定数ではなく RGB の F0 による近似。

Mitsuba 3.9.1 の roughconductor（material=none）と黒下地 roughplastic の BSDF を CUDA で別途サンプリングし、single との差はそれぞれ最大 0.00140、0.00055。白下地の roughplastic は界面の透過処理が異なるため同一視しない。廊下の先頭フレーム（256×144、StableDI、128 spp）でも legacy / single / multi の平均 RGB は 0.2241 / 0.2122 / 0.2126、Mitsuba の roughplastic（2048 spp）は 0.09285。補償による白色炉の改善と、異なる材質モデル間の画像一致は別の評価軸。

参考 [Mitsuba roughplastic](https://github.com/mitsuba-renderer/mitsuba3/blob/v3.9.1/src/bsdfs/roughplastic.cpp)、[Kulla と Conty の補償モデル](https://blog.selfshadow.com/publications/s2017-shading-course/imageworks/s2017_pbs_imageworks_slides_v2.pdf)。

### 塗装と入れ子ガラスのレイヤー BSDF

-BsdfMode layered は multi を土台にした実験用設定。既定は legacy。塗装は clearcoat の被覆率で未塗装面と混合し、clearcoatRoughness を使う屈折率 1.5 の樹脂上面、色付きの拡散下地、内部の等方的な再反射を扱う。外部透過率の余弦平均を屈折率比の二乗で割って内部の脱出率とする。金属下地は初回の屈折方向で GGX を評価し、以後は等方近似。水膜と葉は別扱い。コート厚、干渉、層内の横ずれは未対応。

ガラスのカメラ経路は可視 GGX 法線、出射側 Smith 遮蔽、フレネル分岐、透過時の放射輝度の屈折率補正を使う。外側が空気で閉じた境界の入れ子を想定。透過時だけ媒質を積み降ろしして、外層に戻ったときの屈折率・吸収・散乱を復元する。光子と鏡面モーションは滑らかな界面による近似。重なり合う非入れ子形状、カメラが媒質内から始まる場合、海面を含む複合境界の正確な追跡は対象外。粗いガラスでは微小面の多重散乱を省いており、ガラス内部の異なる面で起きる複数回の反射とは区別する。

~~~powershell
./tools/render_sequence.ps1 -Scene layered_sweep -Width 960 -Height 504 -Frames 1 -Samples 128 -Exr -OidnGuides -OutDir captures/layered-display -BsdfMode layered -SplitDielectric
./tools/render_sequence.ps1 -Scene many_lights -WhiteFurnace -Width 4096 -Height 80 -Frames 1 -Samples 128 -Exr -NoDenoise -FramesOnly -Dxr -OutDir captures/furnace-layers-final -BsdfMode layered
captures/mi-env/Scripts/python tools/check_layers.py captures/furnace-layers-final
~~~

layered の白色炉は従来の 80 行の並びで、16 行ずつ黒・白・有色下地、平行板、粗い単一界面を調べる。後二組は重要度モードの反射率、透過率、屈折方向の検査値（平行板は透過後の方向誤差、単一界面は透過重み付きの出射余弦）。平行板は解析的な平面で分岐を反復し、実メッシュの追跡は layered_sweep で確認する。Mitsuba 3.9.1 の CUDA サンプリングとの最大絶対差は平行板で 0.00281、roughdielectric で 0.00216。白い塗装の反射率は 0.99874〜1.00065。roughplastic（nonlinear 有効）との最大差は黒 0.00239、白 0.82903、有色 0.34854。高粗さでの上面の透過率の扱いが異なり、同一モデルの再現ではない。検査結果は layer_metrics.npz に保存する。

### 高粗さの塗装と Mitsuba roughplastic

`-BsdfMode roughplastic` は layered と同じガラス処理を使い、クリアコートの透過モデルを変更する。対象は clearcoat=1、相対 IOR 1.5、非金属の拡散下地。粗さは clearcoatRoughness で α = roughness²。clearcoat が 0 なら未塗装のまま。金属下地、濡れ、水膜はこの照合の対象外。従来の layered と全体の既定値 legacy は変更していない。

- 表面の反射、屈折後の遮蔽を含む透過、内側からの全反射を含む反射率を可視 GGX 法線で別々に積分する。顔料との往復を色成分ごとに合算する。tools/coat_energy.py で 33×33 の float4 表を再生成できる。追加の格子データは 17424 バイト。
- `-CoatScatter` を追加すると、微小面で失った光を内外の不足量と屈折率で分配する。相反性と総量を保つ近似。Mitsuba の単一散乱に合わせる比較では外す。白い無吸収下地の反射率は補償ありで 0.99874〜1.00065。補償なしでは 0.17210〜0.96377。補償ありの有色下地は Mitsuba との最大差が 0.39436 に広がる。二つの設定は目的が異なる。
- 白色炉の 4 粗さ×4 角度で Mitsuba 3.9.1 CUDA roughplastic（GGX、nonlinear 有効）との RGB 成分最大絶対差は、有色下地で 0.34854 → 0.00352、白下地で 0.82903 → 0.01702。粗さ 1 正面の有色下地は ShaderLab (0.21337, 0.11673, 0.04153)、Mitsuba (0.21311, 0.11665, 0.04152)。
- 球の比較は 384×216、3 点光源、上段は明るい灰色、下段は有色、各列の粗さは .25 / .5 / .65 / 1。共通表示変換の comparison.png は左から layered、roughplastic、Mitsuba。線形 EXR の log(1+RGB) RMSE は 0.057986 → 0.004253。ShaderLab は 128 spp、参照は 1024 spp。カメラ開口や乱数列、数値積分は同一ではない。

~~~powershell
python tools/coat_energy.py
./tools/render_sequence.ps1 -Scene many_lights -WhiteFurnace -Width 4096 -Height 80 -Frames 1 -Samples 128 -Exr -NoDenoise -FramesOnly -Dxr -OutDir captures/rp-match -BsdfMode roughplastic
./tools/render_sequence.ps1 -Scene many_lights -WhiteFurnace -Width 4096 -Height 80 -Frames 1 -Samples 128 -Exr -NoDenoise -FramesOnly -Dxr -OutDir captures/rp-scatter -BsdfMode roughplastic -CoatScatter
captures/mi-env/Scripts/python tools/check_layers.py captures/rp-match
captures/mi-env/Scripts/python tools/check_layers.py captures/rp-scatter
./tools/render_sequence.ps1 -Scene roughplastic_sweep -Width 384 -Height 216 -Frames 1 -Samples 128 -Exr -NoDenoise -FramesOnly -OutDir captures/paint-layered -BsdfMode layered
./tools/render_sequence.ps1 -Scene roughplastic_sweep -Width 384 -Height 216 -Frames 1 -Samples 128 -Exr -NoDenoise -FramesOnly -OutDir captures/paint-roughplastic -BsdfMode roughplastic
captures/mi-env/Scripts/python tools/mitsuba_gallery.py captures/mi-paint --paint --spp 1024 --width 384 --height 216 --compare captures/paint-layered/raw/frame_000000.exr captures/paint-roughplastic/raw/frame_000000.exr
~~~

照合先は [roughplastic の透過率と内部反射率](https://github.com/mitsuba-renderer/mitsuba3/blob/v3.9.1/src/bsdfs/roughplastic.cpp) と [微小面の半球積分](https://github.com/mitsuba-renderer/mitsuba3/blob/v3.9.1/include/mitsuba/render/microfacet.h)。

### GGX 誘電体の Random Walk 参照

tools/coat_walk.py は CPU 倍精度のサンプリング参照。正規化された高さの自由飛行、球冠からの可視法線抽選、フレネル反射、全反射と屈折を繰り返す。透過時は高さを裏側の CDF に変換する。smith は高さを引き継ぎ、independent は衝突後に一様な高さを再抽選する対照実験。後者の初回反射と透過を、分離型 Smith の独立積分でも検査する。1024 ステップで未終了の経路があれば失敗させる。GPU の表やパラメータのフィットには依存しない。通常レンダリングの経路選択や既定値は変更しない。

無吸収・屈折率 1.5 の等方 GGX、ランバート下地、空気側からの入出射。下地の衝突回数 K から色別の重み ρ^K を求める。K=0 は黒下地での反射率に寄与する。白下地は全経路の重みが 1 なので、これだけで参照の正しさは判定できない。実塗膜、偏光、干渉、厚みによる吸収、金属フレークの検証は含まない。

~~~powershell
python tools/sample_coat_walk.py captures/coat-reference --samples 524288
./tools/render_sequence.ps1 -Scene many_lights -CoatDirections -Width 8192 -Height 80 -Frames 1 -Samples 128 -Exr -NoDenoise -FramesOnly -Dxr -OutDir captures/walk-match -BsdfMode roughplastic
./tools/render_sequence.ps1 -Scene many_lights -CoatDirections -Width 8192 -Height 80 -Frames 1 -Samples 128 -Exr -NoDenoise -FramesOnly -Dxr -OutDir captures/walk-layered -BsdfMode layered
./tools/render_sequence.ps1 -Scene many_lights -CoatDirections -Width 8192 -Height 80 -Frames 1 -Samples 128 -Exr -NoDenoise -FramesOnly -Dxr -OutDir captures/walk-scatter -BsdfMode roughplastic -CoatScatter
python tools/check_coat_walk.py captures/coat-reference captures/walk-match captures/walk-layered captures/walk-scatter
~~~

CoatDirections は白色炉の先頭 48 行を黒、白、有色下地に割り当てる。列番号を 64 で割った余りが出射余弦 8 × 方位角絶対値 8 の区画。各区画 128×128 点の中点積分。残りはゼロ。GPU の実 BSDF による余弦付き光量を比較する。comparison.csv の gpu_R は黒下地、R/T は参照の界面脱出率、R1/T1 は微小面衝突が 1 回の部分、se は参照の平均の標準誤差。comparison.html は同じデータと区画別の分布を収録する。TV は各 RGB をそれぞれ総量で正規化した後の区画差の絶対値和の半分。有限標本・積分離散化の誤差も含む。

524288 経路/条件、seed 123、粗さ 0.25/0.5/0.65/1、入射余弦 0.1/0.35/0.7/1、下地 RGB (0.65,0.35,0.1)。高さ相関あり参照に対する 48 成分の等重み平均。

| 方式 | 反射率 MAE | 最大絶対差 | 平均方向 TV |
|---|---:|---:|---:|
| roughplastic | 0.069335 | 0.362772 | 0.025988 |
| layered | 0.006388 | 0.030513 | 0.016676 |
| roughplastic + CoatScatter | 0.009821 | 0.065702 | 0.023146 |

高さ独立の参照でも MAE は順に 0.066778、0.003819、0.011059。粗さ 1・入射余弦 0.1 の表面反射率は smith 0.06986（標準誤差 0.00035）、独立 0.04991、CoatScatter 0.14014。高さ相関だけでは差を説明できない。吸収のない層でエネルギーを回復しても、両側への再配分を方向に依存しない比率にした近似には限界がある。

参考 [Heitz ほかの Smith 多重散乱](https://eheitzresearch.wordpress.com/240-2/) と [Dupuy と Benyoub の球冠サンプリング](https://arxiv.org/abs/2306.05044)。

### 方向依存の Random Walk 補償表

-BsdfMode walkcoat は layered のガラス経路を使い、屈折率 1.5 の透明樹脂上面だけを変更する。clearcoat=1、等方 GGX、非吸収の界面とランバート下地が検証範囲。金属フレークの角度依存や吸収を伴う膜は未検証。既定値は変更しない。-CoatScatter は roughplastic 用なので併用しない。

粗さ 1/16〜1 を 16 点、視線余弦の平方根を 33 点。各点で上面からどちらかの側へ抜けるまで高さ相関ありの経路を 65536 本追い、二回以上の微小面衝突後に空気に戻る確率 M を測る。相関あり Smith の一回反射 R1 は独立に積分。T=1−R1−M。T、M、M の余弦平均、内側からの平均反射率を格納する。追加のローブは M(i)M(o)/(π 平均M) として相反性を保つ。出射の方位角相関までは再現しない。GPU は入出射それぞれ 4 格子点を補間する。表の生データは 8448 バイトで、従来の coat_energy_table.hlsli の 17424 バイトから 51.5% 減。ベース層の GGX 表は別。経路追跡はオフラインのみで追加の影レイはない。

~~~powershell
python tools/bake_coat_walk.py --samples 65536 --seed 8191
./tools/render_sequence.ps1 -Scene many_lights -CoatDirections -Width 8192 -Height 80 -Frames 1 -Samples 128 -Exr -NoDenoise -FramesOnly -Dxr -OutDir captures/walk-lut -BsdfMode walkcoat
python tools/check_coat_walk.py captures/coat-reference captures/walk-match captures/walk-layered captures/walk-scatter captures/walk-lut
python tools/sample_coat_walk.py captures/walk-holdout --holdout --samples 262144 --seed 6101
./tools/render_sequence.ps1 -Scene many_lights -CoatDirections -Width 8192 -Height 80 -Frames 1 -Samples 128 -Exr -NoDenoise -FramesOnly -Dxr -OutDir captures/walk-hold-layered -BsdfMode layered -CoatHoldout
./tools/render_sequence.ps1 -Scene many_lights -CoatDirections -Width 8192 -Height 80 -Frames 1 -Samples 128 -Exr -NoDenoise -FramesOnly -Dxr -OutDir captures/walk-hold-scatter -BsdfMode roughplastic -CoatScatter -CoatHoldout
./tools/render_sequence.ps1 -Scene many_lights -CoatDirections -Width 8192 -Height 80 -Frames 1 -Samples 128 -Exr -NoDenoise -FramesOnly -Dxr -OutDir captures/walk-hold-lut -BsdfMode walkcoat -CoatHoldout
python tools/check_coat_walk.py --holdout captures/walk-holdout captures/walk-hold-layered captures/walk-hold-scatter captures/walk-hold-lut
~~~

標準の参照フォルダと既存 3 モードの測定は前節の手順で生成する。比較用に別フォルダへ参照 npz を複製してもよい。未使用の粗さ .28/.47/.72/.91 と余弦 .075/.23/.56/.92 の 16 条件で、相関あり参照に対する有色塗装の RGB 平均絶対誤差は layered 0.008482、CoatScatter 0.010069、walkcoat 0.000364。平均方向 TV は順に 0.021614、0.029751、0.016551。表面反射率は黒下地の積分から、透過率は白下地と黒下地の積分差から推定した。walkcoat の平均絶対誤差はそれぞれ 0.000397 と 0.000534。独立高さのモデルは別の仮定なのでこの改善率を適用できない。

roughplastic_sweep、640×360、外部デノイズなしの出力間隔は、32 spp・16 枚で CoatScatter 13.91 ms、walkcoat 19.55 ms、128 spp・32 枚では 19.99 ms、17.79 ms。ファイル時刻に基づく値で、GPU 単独の性能や高速化率は判断できない。

### 多重反射の方位角相関

`-BsdfMode walkcoat -CoatAzimuth` で有効化。既定は従来の方位角一様モデル。
`python tools/bake_coat_azimuth.py` は IOR 1.5 の高さ相関 Smith 界面について、粗さ16点、入射余弦16点、各131072経路で上面の複数回反射だけを集計する。
両ベクトルを外向きにとり、方位角差を φ とする。q = u(i)u(o)、u(μ)² = a(1−μ²)/(1−bμ²) として、従来の多重反射に (1−q²)/(1+q²+2q cos φ) を掛ける。
出射側の u の平均を投影光束で重み付けして、入射別の −cos φ の平均を近似する。フーリエ各次数でランク1。高次は独立には測定しない。a は 0.99 以下に制限。一次反射、顔料、経路生成 PDF は従来どおり。鋭いピークでは分散増加に注意。

追加の係数は float2 × 16 で論理128バイト。実行時は隣接2点を補間する。
CoatDirections の従来版と有効版を check_coat_walk.py に順に渡すと comparison.html と CSV に比較を出力する。
高さ相関ありの未使用16条件（CoatHoldout、8192×80、128 spp）で黒下地の方位角 TV 平均 0.02638 → 0.00530、顔料込みの64区画 RGB 平均 TV 0.01655 → 0.00832。高さ独立モデルでは高粗さで方位角誤差が増える場合がある。
roughplastic_sweep 640×360、128 spp、32フレームの raw EXR 更新間隔平均はオフ→オンで40.4→46.8 ms、逆順ではオン46.5、オフ45.6 ms。読み戻しと保存を含み GPU 単体の時間ではない。

### 方位角相関を使う重点サンプリング

`-BsdfMode walkcoat -CoatSampling` で CoatAzimuth も有効になる。非金属で被覆率1の不透明な塗装（IOR 1.5、葉を除く）が対象。部分被覆、金属フレーク、水膜には従来の提案を使う。CoatUniformPhi を追加すると反射関数を固定したまま多重反射の提案だけ方位角一様に戻せる。

表面と顔料の推定反射量から選択確率を決め、表面は一次反射の GGX VNDF と多重反射に分ける。後者では μ の CDF を [cμ/(1+(c−1)μ)]²、c = 1+0.6/roughness² と近似する。係数は経験値。条件付き方位角は単位円上の一様な z を (z−q)/(1−qz) で変換する。追加 LUT は不要。立体角密度は CDF の微分と K/(2π) の積。NEE と継続経路で共通の bsdfPdf を使い、VNDF の裏面反射は再抽選せず寄与ゼロとする。

白色炉での再現例（PowerShell）

```powershell
$p = @{ Scene='many_lights'; BsdfMode='walkcoat'; Width=8192; Height=80; Frames=1; Exr=$true; NoDenoise=$true; FramesOnly=$true; Dxr=$true }
./tools/render_sequence.ps1 @p -CoatDirections -CoatAzimuth -Samples 128 -OutDir captures/azimuth-lut
./tools/render_sequence.ps1 @p -WhiteFurnace -Samples 4 -CoatAzimuth -OutDir captures/paint-mcAzimuth
./tools/render_sequence.ps1 @p -WhiteFurnace -Samples 4 -CoatSampling -CoatUniformPhi -OutDir captures/paint-mcUniform
./tools/render_sequence.ps1 @p -WhiteFurnace -Samples 4 -CoatSampling -OutDir captures/paint-mcSampling
python tools/check_coat_sampling.py captures/azimuth-lut captures/paint-mcAzimuth captures/paint-mcUniform captures/paint-mcSampling
```

線形 RGB の RMSE。白色炉は黒・白・色付きの各16条件、8192列で決定論的な方向積分と比較。炉では表面と拡散の分岐を層化。通常シーンは roughplastic_sweep、384×216、4 spp、seed 317、静止8フレームのデノイズ前 EXR を seed 0 の CoatAzimuth 128 spp 1枚と比較した。

| 条件 | 従来 | 新方式で方位角一様 | 新方式 |
| --- | ---: | ---: | ---: |
| 白色炉 | 0.023387 | 0.009488 | 0.008724 |
| 塗装シーン | 0.031873 | 0.023765 | 0.023744 |

通常シーンの方位角単独の差は小さく、フレームによって逆転する。高 spp 参照にもノイズが残る。等サンプル数での比較で、等時間の性能は未測定。

### 光源分布と BSDF の積による直接光の重点サンプリング

`-ProductCandidates 4` で有効化。1（既定）は従来の MIS、2〜16 は新規候補の再抽選。ReSTIR DI、BSDF 単独、白色炉との併用は不可。発光メッシュ全体、環境、各発光球で個別に代表を選び、各組の遮蔽判定は最大1回。点光源、太陽円盤の処理は変わらない。対象光源がないと効果はない。

光源側 MIS 重みと逆 PDF を含む遮蔽前の RGB 寄与 X から最大絶対成分 w を求める。球は方向を選んでから実際の発光と霧を掛ける。選択した X/w に全重みの和を候補数で割った値を掛け、元の MIS 推定量の平均を保つ。裏面も候補数には含める。既存の BSDF 経路の重みは変更しない。追加の履歴や候補バッファは不要。遮蔽の多いシーンや元から分布の合うシーンでは追加評価が割に合わない場合がある。

静止シーンの再現例。PowerShell で実行し、ほかのシーンでは scene と出力先を変更する。

```powershell
$p = @{ Scene='mixed_lights'; Width=384; Height=216; Exr=$true; NoDenoise=$true; FramesOnly=$true; BsdfMode='walkcoat'; CoatSampling=$true }
./tools/render_sequence.ps1 @p -Frames 1 -Samples 128 -OutDir captures/product-mixedref
foreach ($k in 1,4) {
  ./tools/render_sequence.ps1 @p -Frames 8 -Samples 4 -Seed 317 -ProductCandidates $k -OutDir "captures/product-mixed$k"
}
python tools/check_product_sampling.py captures/product-mixedref captures/product-mixed1 captures/product-mixed4
```

DX12、線形 RGB の実測。左が1候補、右が4候補。時間方向 RMS は各画素・各色のフレーム間不偏分散を平均した平方根。MAE は128 sppの単一フレームが基準。出力間隔は run.json の rawOutputIntervalMs で、短い連番の読み戻し・保存を含み、GPU 単体の時間ではない。

| シーン | MAE | 時間方向 RMS | 出力間隔 ms |
| --- | --- | --- | --- |
| mixed_lights | 0.40733 → 0.34383 | 2.21419 → 2.17006 | 16.50 → 24.62 |
| environment_lights | 0.20741 → 0.17237 | 0.41875 → 0.35659 | 2.36 → 2.97 |
| textured_lights | 0.03862 → 0.03059 | 0.12031 → 0.10731 | 12.99 → 14.89 |
| sphere_lights | 0.11986 → 0.11724 | 1.35420 → 1.34289 | 2.14 → 6.84 |

### 積サンプリングの候補数をGPUで適応配分する

Release の shaderlab を再ビルドし、上の比較例で `-AdaptiveProduct` を指定する。ProductCandidates は上限（省略時4、2〜16）。EXR 連番で利用する。固定方式は従来どおり。ReSTIR DI、AdaptivePixels のパイロット分割、白色炉、BSDF 単独モードとは併用しない。

* 材質の粗さ、金属度、クリアコートのほか、球の見かけの立体角、発光三角形の選択確率の多様度 1−Σp²、環境マップの有効立体角比 1/(4π∫p²dω) を使う。三角形の分割や光源の位置によって指標の有効性は変わる。
* 一次面では光源種別ごとに最初の候補の遮蔽前の重み w を log₂(1+8w) に変換し、平均・分散を係数0.2で指数更新する。ゼロも含む。今回の候補数は抽選前に確定し、正規化にも実際の本数を使う。二次面以降は履歴を使わず予算を抑える。
* 3種のFP16統計と表面識別用の16ビット深度・短縮IDをGPUの16バイト/画素に保存。1080pで約31.6 MiB。CPUへの追加読み戻しなし。同一画素で物体または深度が不一致ならリセットする。再投影はなく、ID衝突、カメラ移動、照明変化で一時的に予算がずれる可能性がある。過去の色は合成しない。
* ProductCounts は診断用。線形RGBに候補総数、抽選組数、履歴のあった一次面の組数を記録する。同一フレームでの更新も含む。1 spp の mixed_lights で履歴を使用した組数は先頭から 0、247431、247407。連番先頭でのリセットとフレーム間の保持を確認した。

```powershell
# 上の mixed_lights の $p と固定方式の出力を使用
./tools/render_sequence.ps1 @p -Frames 8 -Samples 4 -Seed 317 -AdaptiveProduct -OutDir captures/product-mixed-auto
./tools/render_sequence.ps1 @p -Frames 8 -Samples 4 -Seed 317 -ProductCounts -OutDir captures/product-mixed-counts
python tools/check_product_sampling.py captures/product-mixedref captures/product-mixed1 captures/product-mixed4 captures/product-mixed-auto captures/product-mixed-counts
```

上の4 spp・8フレームの条件で測定。候補削減率は同じ抽選組数で毎回4候補を生成する場合に対する値。

| シーン | 平均候補数 | 候補削減率 | 適応 MAE | 適応 時間方向 RMS | 出力間隔 ms |
| --- | ---: | ---: | ---: | ---: | ---: |
| mixed_lights | 1.60 | 60.1% | 0.36416 | 2.17883 | 6.57 |
| environment_lights | 1.87 | 53.2% | 0.18673 | 0.37246 | 7.11 |
| textured_lights | 1.93 | 51.6% | 0.03295 | 0.11007 | 19.35 |
| sphere_lights | 1.01 | 74.6% | 0.11912 | 1.34945 | 2.14 |

固定1候補より誤差は減り、固定4候補より増えた。短い計測で環境光と発光テクスチャでは固定4候補より出力間隔が長かった。別途 mixed_lights を同解像度、16 spp、seed 0、24フレームで測ると、固定4候補 → 適応で出力間隔 16.91 → 11.00 ms、時間方向 RMS 1.09862 → 1.10365。GPU 単体の処理時間ではなく、履歴の帯域や分岐の影響も未分離。

### タイル配分と DX12 GPU タイムスタンプ

`-ProductTile 16` は AdaptiveProduct を有効にする。選択肢は 4、8、16。0（既定）ならタイル化せず、従来の画素配分には -AdaptiveProduct を明示する。上限は -ProductCandidates（既定4）。Release を再ビルドする。

```powershell
cmake --build build --config Release --target shaderlab --parallel 4
$b = @{ Scene='mixed_lights'; Width=384; Height=216; Frames=20; Samples=4; Seed=317; Exr=$true; NoDenoise=$true; FramesOnly=$true; BsdfMode='walkcoat'; CoatSampling=$true; GpuTiming=$true; GpuWarmupMs=600 }
./tools/render_sequence.ps1 @b -AdaptiveProduct -OutDir captures/warm-mixed-pixel
./tools/render_sequence.ps1 @b -ProductCandidates 4 -OutDir captures/warm-mixed-fixed
foreach ($t in 4,8,16) {
  ./tools/render_sequence.ps1 @b -ProductTile $t -OutDir "captures/warm-mixed-$t"
}
# product-mixedref は上の128 spp 参照
python tools/check_product_sampling.py captures/product-mixedref captures/warm-mixed-fixed captures/warm-mixed-pixel captures/warm-mixed-4 captures/warm-mixed-8 captures/warm-mixed-16
```

前フレームの一次面で観測した各光源種別の先頭候補の重みと光沢度を画素ごとに保存する。同一画素で複数回観測した場合は最後の値を使う。既存の前処理で各タイルを4×4に区切り、各区画の参照位置をフレームごとに変更する。圧縮した寄与の空間分散と光沢度から需要を求め、前回の需要と半々で混ぜる。先頭フレームは共通の初期値。画素履歴に加えてタイル当たり16バイトを使う。387×219の端数タイルでも診断出力を確認した。

一次面では同じタイルの同じ光源グループで候補数をそろえる。二次面以降は1候補に固定。光源種別・遮蔽・経路長による分岐は残る。画素版と違い物体IDによる履歴棄却は行わない。移動中は予算の追従が遅れることがある。過去の色は合成しない。

DX12 EXR の -GpuTiming で frame_gpu.csv を出力する。直接キューの3点のタイムスタンプとキュー周波数から setup_ms（UAV消去・前処理）、main_ms（メイン描画）、total_ms（両端の差）を算出。既存のキャプチャ完了待ち後に読む。Present、画像転送、ファイル保存は含まない。-GpuWarmupMs は出力前の同一時刻での反復描画時間で計測を自動的に有効にする。run.json の gpuMedianMs は全出力フレームの合計時間の中央値。予熱なしでは途中でGPU時間が急変したため、以下は600 ms予熱後の測定。

DX12の不透明な非legacy EXRでは、シェーダーが使わないフォトングリッド246 MiBの消去を省き、一時出力領域だけを消去する。確保容量は変わらない。変更前後の混合照明5方式×12フレームで線形RGBの最大絶対差は0。

| シーン・方式 | GPU合計中央値 ms | p95 ms | RMSE | 時間方向 RMS |
| --- | ---: | ---: | ---: | ---: |
| mixed_lights 固定4 | 1.992 | 2.051 | 2.2091 | 2.1787 |
| 同 画素 | 1.101 | 1.136 | 2.2191 | 2.1885 |
| 同 4×4 | 1.119 | 1.177 | 2.2237 | 2.1933 |
| 同 8×8 | 1.044 | 1.075 | 2.2241 | 2.1937 |
| 同 16×16 | 1.014 | 1.037 | 2.2258 | 2.1954 |
| environment_lights 画素 | 0.564 | 0.581 | 0.3802 | 0.3742 |
| 同 16×16 | 0.491 | 0.511 | 0.3884 | 0.3822 |

混合照明で順序を反転した再計測では16×16が1.008 ms、画素版が1.104 ms。いずれも384×216、4 spp、20フレーム、seed 317。128 spp参照にも誤差が残る。実行時間の差には二次面の候補削減と統計更新の軽量化も含まれ、分岐効率だけの効果ではない。

## Wave Intrinsics と経路キューの比較実験

DX12 の WaveOps 対応 GPU 向け。既定の描画は従来のまま。以下は静止シーンを同じ乱数シードで比較する PowerShell の例。実行先は空き容量に余裕のあるドライブにする。EXR のほかに線形フレームを保存するので、複数方式の高解像度比較は数 GB 以上になる。

```powershell
./tools/benchmark_wavefront.ps1 -Scenes mixed_lights,environment_lights,textured_lights `
  -Variants inline,share,shadows,fifo,paths,paths-share -Rounds 2 -Frames 20 `
  -ReferenceSamples 128 -GpuWarmupMs 1500 -OutDir "$env:TEMP/shaderlab-wave-study"
```

出力先の `comparison.html` を開き、シーンと乱数シードを選び、比較したい行をクリックする。GPU 時間、先頭フレーム、時間変動をオフラインで確認できる。ラウンドごとに実行順を反転し、乱数シードを 1 増やす。同じラウンドでは全方式のシードを揃える。比較の初期値は 384×216、4 spp、16×16 タイル、候補上限 4、walkcoat、デノイズなし。各シーンの高 spp 参照は別シードの先頭 1 枚。動く被写体の全フレームをその 1 枚と比較する用途には使えない。

| 比較名 | render_sequence.ps1 への追加引数 | 変更点 |
|---|---|---|
| inline | なし | 16×16 タイルの基準 |
| share | `-WaveProposals` | 発光メッシュ上の点と環境マップから生成した方向をレーン間で共有 |
| shadows | `-WavefrontMode shadows` | 一次面で選択したメッシュと環境の影判定を別キューで処理 |
| paths | `-WavefrontMode paths` | 一次面の不透明な反射から続く経路を拡散と光沢に分類 |
| fifo | `-WavefrontMode paths -WaveFifo` | 分類コストを調べるための単一キュー。予約順は GPU の実行順に依存 |
| paths-share | `-WavefrontMode paths -WaveProposals` | 分類と候補共有を併用 |
| fifo-share | `-WavefrontMode paths -WaveFifo -WaveProposals` | 分類なしと候補共有を併用 |

### 何を共有するか

[WaveReadLaneAt](https://learn.microsoft.com/en-us/windows/win32/direct3dhlsl/wavereadlaneat) で各レーンの最初の光源候補を読む。受光点の位置や向きで変わる距離、立体角 PDF、BSDF、MIS、可視性は受光点ごとに計算する。環境マップのない解析的な空、球光源、点光源は共有しない。共有先は候補番号のビットを反転し Gray 符号化してレーン番号に XOR する。近い番号だけで同じ組を共有すると、画素ごとの分散が同じでも局所平均の変動が増えやすい。レーン番号と画面上の距離の対応は GPU 依存。[WaveActiveBallot](https://learn.microsoft.com/en-us/windows/win32/direct3dhlsl/waveballot) で現在の反復に参加していない参照元を除外し、その場合は独立に生成する。タイル版の二次面以降は候補 1 個なので交換しない。

### キューの範囲と追加メモリ

[pbrt の Wavefront 実装](https://pbr-book.org/4ed/Wavefront_Rendering_on_GPUs/Path_Tracer_Implementation) を参考に、分割位置を最初の反射に限定した。ガラスの反射・屈折や表面下散乱に入る一次経路は従来のループで処理する。paths は方向、スループット、直前の PDF、時刻、乱数状態と必要なレイの微分を保持し、次の描画でバウンス 1 から追跡する。影キューと経路キューは別実験。どちらも画素に紐づくリストを最後にたどり、大気透過率を乗じた寄与を加算する。CPU にキュー長を戻さない。

各種類につきアクティブなレーン群でカウンターを 1 回予約し、[WavePrefixCountBits](https://learn.microsoft.com/en-us/windows/win32/direct3dhlsl/waveprefixcountbytes) で各レーンの格納先を決める。状態はフィールド別の連続配列。帯の行数を R、幅を W、1 キューの上限を C とすると追加バイト数は次の通り。

```text
16 × (1 + W × R + スロット数 × レコード長)
```

- paths は 1 サンプル最大 1 本。C が W × R × spp 以上なら 2 種のキューが同じ配列の両端から伸びるため C スロットで足りる。基本のレコード長は uint4 が 4 個、円形の Ray Cone は 5 個、異方性の微分を含む場合は 8 個。
- shadows は 1 サンプル最大 2 本、2C スロット、長さ 3。paths も上限を小さく指定した場合は 2C スロットを別々に確保する。どちらも容量超過分はその場で追跡する。
- `-WaveBatchRows` で帯の高さを指定できる。通常は paths が約 105 万、shadows が約 52 万サンプルを目安に分割する。小さくするとキューの再利用が進む一方、描画と同期の回数が増える。明示的な `-WaveCapacity` は自動分割を解除する。
- `-WaveQueueCounts -NoDenoise -FramesOnly` で診断用 EXR を出力する。R は拡散またはメッシュ、G は光沢または環境、B は上限を超えてその場で処理した件数。fifo は予約成功分が R に集まる。輝度や速度の測定とは分ける。
- キューには DX12 の EXR と product MIS が必要。ReSTIR、Path Guiding、画素ごとの適応 spp、ガラスの層分離、間接光のみの出力、候補数 AOV との併用は対象外。DXR を併用する場合は静的メッシュが必要。

### 測定と判定

`frame_gpu.csv` の total_ms は setup_ms と main_ms の合計。trace_ms と resolve_ms は main_ms 内の追跡と合成で、全帯の区間を合算する。GPU タイムスタンプは前処理から合成までを対象とし、CPU 読み戻し、保存、予熱は含まない。表示する区間ごとの中央値の和と合計の中央値は一致しないことがある。

`tools/check_wavefront.py` は線形 RGB の時間標準偏差の二乗平均平方根と、log(1 + max(RGB, 0)) の 4×4 非重複ブロック平均の時間変動を集計する。端数の行と列はブロック集計から外す。paired_above_001 はいずれかの色成分の絶対差が 0.01 を超えた延べ画素数。最大差の座標とフレームは 0 始まり。キューだけを変更した場合の回帰検出に使う。共有時は乱数列が変わるため、同一シード差に加えて高 spp 参照と時間変動を確認する。

### 実測値

GeForce RTX 4070 Ti、ドライバー 610.88、DX12 Release。GPU タイムスタンプの単位は ms。384×216、4 spp、候補上限 4、20 フレーム、予熱 1,500 ms。シード 317 と 318 の 2 回で処理順を反転し、各回の中央値を平均した。128 spp 参照との RMSE と時間変動も各回の値を平均した。

| シーン | inline | share | shadows | fifo | paths | paths-share |
|---|---:|---:|---:|---:|---:|---:|
| mixed_lights | 1.010 | 0.955 | 1.033 | 0.914 | 0.935 | 0.885 |
| environment_lights | 0.493 | 0.461 | 0.511 | 0.397 | 0.403 | 0.384 |
| textured_lights | 0.780 | 0.823 | 0.889 | 0.929 | 0.926 | 0.781 |

| シーン | 併用時の時間短縮率 | 参照 RMSE 基準 → 併用 | 4×4 時間変動 基準 → 併用 |
|---|---:|---:|---:|
| mixed_lights | 12.39% | 2.2153 → 2.2147 | 0.03921 → 0.04014 (+2.39%) |
| environment_lights | 22.03% | 0.3903 → 0.3921 | 0.03437 → 0.03465 (+0.81%) |
| textured_lights | −0.13% | 0.11239 → 0.11239 | 0.01327 → 0.01421 (+7.10%) |

混合照明と環境光では分類を省いた fifo が paths より速い。処理を分けることでカメラ側の処理が短くなる効果と、キューのメモリ往復や分類の費用の両方が入る。経路分類が単独で効いたとはいえない。影キュー単独は全例で遅くなった。発光テクスチャでは時間短縮と画質の両面から inline を維持する。テストしたシーンや GPU 以外にこの順位を外挿しない。

候補共有なしの 3 方式 × 3 シーン × 2 回では、基準との差が 0.01 を超えた画素は 0。予熱 600 ms の初回実験では mixed_lights の paths で 9 画素、768×432 の environment_lights では各回 3 画素と 1 画素に差が出た。すべて先頭フレームに集中していた。予熱の延長だけで解消するかは未確定で、ビット一致は保証しない。

別の予備実験では、共有先に近いレーン番号を使うと environment_lights で横方向の隣接共分散を平均分散で割った値が 0.0002 から 0.162 に上がった。現方式で −0.0007。4×4 の時間変動は基準比 +16.8% から +0.7% に下がった。384×216、4 spp、20 枚、シード 317。隣接画素の指標が低くても同じブロック内の離れた画素に相関が残り得る。

別途、CC0 の都市と森林で paths を確認した。384×216、4 spp、12 フレーム、シード 317、予熱 600 ms、各 1 回。cc0_city は DXR で 4.578 → 3.707 ms、cc0_forest は風による変形があるためソフトウェア交差判定で 43.657 → 38.871 ms。どちらも同一シードの平均絶対差は約 10⁻⁸。森林の時間変動には実際の動きも含む。

### 共有回数と連続再描画の測り方

`-WaveProposalCounts` は wavefrontMode が inline のときに候補共有を有効化して、対象のメッシュと環境マップについて、最初の候補の数 R、他レーンから読めた数 G、参照できず独立に生成した数 B を EXR に保存する。余弦や遮蔽による棄却前の数で、候補数 1 の二次面も R に含む。生成を省けた割合は G / (R + G + B)。この診断用シェーダーではコンパイラが不要な処理を消せるので、速度は必ず通常の輝度出力で測る。

```powershell
$common = @{ Scene='mixed_lights'; Width=384; Height=216; Samples=4; Frames=20; Exr=$true;
             Seed=317; BsdfMode='walkcoat'; CoatSampling=$true; ProductTile=16;
             NoDenoise=$true; FramesOnly=$true; GpuWarmupMs=600 }
./tools/render_sequence.ps1 @common -OutDir "$env:TEMP/wave-base"
./tools/render_sequence.ps1 @common -WaveProposalCounts -OutDir "$env:TEMP/wave-counts"
python tools/check_wavefront.py "$env:TEMP/wave-base" "$env:TEMP/wave-counts"
```

| シーン | 共有なしで要求される候補数 | 共有時の生成数 | 生成削減率 |
|---|---:|---:|---:|
| mixed_lights | 40,658,436 | 22,751,236 | 44.04% |
| environment_lights | 18,996,151 | 11,363,255 | 40.18% |
| textured_lights | 22,423,970 | 11,363,746 | 49.32% |

上記の 20 枚では 3 シーンとも B は 0。発光テクスチャでは生成をほぼ半減しても時間を短縮できなかった。共有する値を転送する費用と、受光点ごとに残るテクスチャのフィルタリングや BSDF 評価を含めて判断する。

`-GpuReplay` は撮影時の定数をフレームごとに保存して、画像出力完了後に同じ先頭フレームでタイル履歴をリセットして予熱し、全フレームを順番に再描画する。各フレームでフェンスを待ってタイムスタンプを取得し、画像の読み戻しとファイル保存を省く。この場合 `frame_gpu.csv` は再描画分、`frame_capture_gpu.csv` は画像を保存したときの計測分。撮影時も GPU 時間そのものに CPU 転送や保存を足していない。再描画は GPU がアイドルになる間隔の影響を分けるための対照実験で、アプリ全体のスループットや映像エンコード時間は測っていない。

```powershell
./tools/benchmark_wavefront.ps1 -Scenes mixed_lights,environment_lights `
  -Variants inline,fifo,paths,paths-share,fifo-share -Width 1920 -Height 1080 `
  -Frames 12 -GpuWarmupMs 1500 -GpuReplay -OutDir "$env:TEMP/shaderlab-wave-hd"
```

フル HD の連続再描画。4 spp、12 枚、シード 317、各 1 回、予熱 1,500 ms。自動分割は 128 行ずつ 9 帯、追加キュー 63.75 MiB。括弧内は p95、単位は ms。

| シーン | inline | fifo | paths | paths-share | fifo-share |
|---|---:|---:|---:|---:|---:|
| mixed_lights | 19.301 (19.657) | 19.358 (19.753) | 19.189 (19.774) | 18.604 (19.107) | 18.491 (19.061) |
| environment_lights | 8.545 (9.158) | 7.757 (8.164) | 7.826 (8.048) | 7.533 (7.836) | 7.545 (7.775) |

paths-share は混合照明で 3.61%、環境光で 11.84% 短縮。4×4 画素平均の時間変動はそれぞれ 2.66%、1.00% 増えた。候補共有を切ると両シーンで基準との差の最大値は 0.000046 未満だった。小さい画像での時間短縮率をそのまま映像の解像度に当てはめることはできない。撮影時に mixed_lights の paths が中央値 76.424 ms、p95 が 162.704 ms に達した同一プロセスでも、連続再描画では 19.189 ms と 19.774 ms だった。変動の原因は未特定。保存ありの運用では撮影時の値も見ること。

端の処理の検証では mixed_lights、191×107、3 spp、4 枚、シード 317、17 行単位に設定した。候補診断では 3,105 回が独立生成に戻った。各経路キューの上限を 11 にした別の試行では拡散 308 件、光沢 308 件、上限超過によるその場での追跡 231,718 件。通常容量と制限時の両方で基準との最大絶対差は 0.000031 未満だった。

フル HD の追加比較では、同じ連続再描画コマンドで `-WaveBatchRows 540 -Variants inline,share,paths-share` を指定した。2 回目は `-Seed 318 -Variants paths-share,share,inline` とした。キューを 2 帯で再利用する場合の追加メモリは 268.95 MiB。自動設定より約 205 MiB 増える。帯を変えると境界のレーンの組み合わせも変わり得る。以下は各回の GPU 時間中央値の平均。

| シーン | inline | share | paths-share | 併用時の短縮率 | 併用時の 4×4 時間変動 |
|---|---:|---:|---:|---:|---:|
| mixed_lights | 19.345 ms | 18.354 ms | 17.305 ms | 10.55% | +2.60% |
| environment_lights | 8.475 ms | 7.999 ms | 7.061 ms | 16.68% | +0.93% |

混合照明では 1 回目 10.28%、2 回目 10.82% の短縮。環境光でも両試行で短縮した。差はタイムスタンプ間の計算時間に限る。GPU の追加メモリを抑える場合は share 単独、映像の局所的な明滅を抑えたい場合は候補共有を切った方式から試す。フル HD の結果には高 spp 参照がないため、収束誤差の改善を示すものではない。

## シーンごとの Wavefront 自動選択

`tools/render_sequence.ps1 -WavefrontMode auto` は DX12 の EXR 連番で使用できる。最初に同じ解像度、spp、開始フレーム、シーンで短い GPU 計測を行い、そのクリップ全体で同じ処理方式とキュー容量を使う。これまでの手動指定と既定の inline は引き続き使用できる。

```powershell
./tools/render_sequence.ps1 -Scene mixed_lights -Width 1920 -Height 1080 -Samples 4 `
  -Frames 48 -Exr -NoDenoise -FramesOnly -BsdfMode walkcoat -CoatSampling `
  -WavefrontMode auto -WaveMemoryMiB 320 -GpuTiming -GpuWarmupMs 1200
```

| 指定 | 動作 |
|---|---|
| `-WavefrontMode auto` | 未計測なら試走。タイル未指定時は 16×16、候補上限未指定時は 4。測定対象にできる機能は経路キューと同じ |
| `-WaveMemoryMiB 64` | キューの追加領域を 64 MiB 以下に制限。既定 320 MiB。0 の場合はキューを作らない。シーン、出力、履歴などのメモリは別 |
| `-WaveCacheOnly` | 短いプレビュー向け。保存済み設定がなければ試走せず inline を選択 |
| `-WaveRefresh` | キャッシュを読まずに再計測。ドライバー変更や撮影区間の変更ではキーも変わる |
| `-WaveProposals` | 候補共有を明示的に有効にする。自動選択中は共有の有無を固定し、画素間の相関が変わる方式を速度だけで切り替えない |

`-WaveRefresh` と `-WaveCacheOnly` は同時に使えない。キューの高さ、容量、分類の手動指定や診断用カウンターも auto とは併用しない。試走はシーケンス先頭から 20 枚分の時刻で行う。出力が 20 枚より短い場合でも同じ長さを使う。途中でカメラが移動しても自動で方式は変更しない。負荷が大幅に異なるショットは区間を分けて計測する。

### 選択基準

1. 出力、ガイド、タイル履歴の後に残るバッファ容量とメモリ指定の両方を満たす構成を列挙する。比較対象は inline、拡散と光沢を分ける paths、両者をまとめる fifo、メッシュまたは環境の影判定がある場合の shadows。
2. 帯のメモリ上限はユーザー指定と 64 MiB 以下の 2 通り。1 行に必要な量は `16 × 幅 × (1 + spp × D)` バイト、別途カウンターに 16 バイト。D は paths と fifo ではレイの微分に応じて 4、5、8 のいずれか。shadows は 3 × 2。容量上限 8,388,608 件も守る。入る最大行数から最小帯数を求め、必要な行数を均等化する。共有時は可能な範囲で 16 行の倍数に揃える。同じ高さの候補は 1 回だけ測る。
3. 候補ごとに別の一時ディレクトリを使い、DXC のコンパイルだけを最大 4 並列で実行する。GPU を測るときは 1 方式ずつ実行する。試走用の `--gpu-probe` は予熱 700 ms の後、通常のタイル履歴を更新して GPU タイムスタンプだけを取得する。画像を読み戻さず、先頭 2 枚は統計から除外する。
4. 最初と最後の inline の速い側と比較する。基準の中央値が 10% を超えて離れた場合や、基準の p90 が中央値の 1.35 倍を超える場合は inline を維持する。候補には中央値で 3% 以上の短縮、対応する 18 枚のうち 13 枚以上で短縮、p90 が基準 p90 の 1.03 倍以下かつ自分の中央値の 1.35 倍以下を要求する。最速候補から 2% 以内では追加メモリが少ない方を優先する。これらは揺れの大きい測定を避けるための経験値で、統計的な保証はない。
5. 試走の選択結果を `wave_selection.json`、実際のモード、容量、キャッシュ使用、選択費用を `run.json` に保存する。実際の所要時間には起動とシェーダーの準備も含まれる。選択の費用は `waveSelectionMs`、アプリ単体は `renderProcessMs`。別途 `-GpuTiming` や `-GpuReplay` を付けると本番のフレーム別時間も記録できる。

### 再利用と検証

選択結果と採用した DXIL はローカルの `%LOCALAPPDATA%\ShaderLab\wave-cache` に保存する。生成済みシーンとジオメトリ、テクスチャ、シェーダー、レンダラー、計測コード、実行条件、コンパイラのファイル情報、GPU、ドライバーが照合対象。出力先、枚数、乱数シードは除外する。auto のシードは 16 ビットずつ定数バッファへ渡すため、別のシードでも同じバイナリを再利用できる。GPU の照合には描画時と同じ [DXGI のアダプター選択](https://learn.microsoft.com/en-us/windows/win32/api/dxgi1_6/nf-dxgi1_6-idxgifactory6-enumadapterbygpupreference)と [ドライバーのバージョン取得](https://learn.microsoft.com/en-us/windows/win32/api/dxgi/nf-dxgi-idxgiadapter-checkinterfacesupport)を使う。識別に失敗した場合は永続キャッシュを使わない。

読み出し時には現在の容量制限と保存済みの時間列から選択を再計算する。バイナリの形式、長さ、チェックサムを照合できなければ通常のコンパイルへ戻す。ローカルキャッシュは他者から受け取った実行コードの検証用ではない。プロファイルはローカル生成したものを使う。

```powershell
./tools/benchmark_wavefront.ps1 -Scenes mixed_lights,environment_lights,textured_lights `
  -Variants inline,paths,auto,share,paths-share,auto-share -GpuReplay -WaveRefresh `
  -Rounds 2 -Frames 20 -ReferenceSamples 128 -GpuWarmupMs 900 -OutDir "$env:TEMP/lights"
./tools/benchmark_wavefront.ps1 -Scenes mixed_lights,environment_lights `
  -Variants inline,share,paths-share,auto-share,auto -GpuReplay -WaveRefresh `
  -Rounds 2 -Frames 12 -Width 1920 -Height 1080 -GpuWarmupMs 1200 -OutDir "$env:TEMP/hd"
python tools/wave_auto_summary.py captures/auto-result "$env:TEMP/lights" "$env:TEMP/hd"
```

ベンチマークの `-WaveRefresh` は最初のラウンドだけに適用する。2 回目はシードを変え、実行順を逆転する。集計では auto を inline、auto-share を share と比較するため、共有ありを測るときは share も含める。出力先の `index.html` は自己完結した各試行の比較ページと CSV への目次で、シーン名から採用理由、試走時間、色、時間変動を確認できる。元の EXR はベンチマークの出力先に残る。

### 自動選択の測定例

RTX 4070 Ti、ドライバ 610.88、4 spp、デノイズなし。7 シーン、15 条件、各 2 シードの [一覧](../captures/wave-auto-study/index.html) と [集計 CSV](../captures/wave-auto-study/summary.csv)。各行はシード 317 と 318 で測った連続再描画の GPU 時間中央値を平均し、その比から短縮率を求めた。各組の左は同じ候補共有条件での固定 inline、右は auto。キューの上限は指定がなければ 320 MiB。

| シーン | 解像度 | 候補共有 | 自動選択 | GPU ms/枚 | 短縮率 |
|---|---|---|---|---:|---:|
| mixed_lights | 384×216 | なし | FIFO 216 行 | 1.019 → 0.920 | 9.7% |
| mixed_lights | 1920×1080 | なし | paths 540 行 | 19.617 → 18.481 | 5.8% |
| mixed_lights | 1920×1080 | あり | FIFO 544 行 | 18.664 → 17.900 | 4.1% |
| environment_lights | 1920×1080 | なし | FIFO 540 行 | 8.565 → 7.533 | 12.0% |
| cc0_city (DXR) | 384×216 | なし | paths 216 行 | 4.625 → 3.692 | 20.2% |
| cc0_forest | 384×216 | なし | paths 216 行 | 44.268 → 39.305 | 11.2% |

混合照明のフル HD で候補共有ありの固定 paths 128 行は 18.759 ms/枚。自動選択の FIFO はこれより 4.6% 短く、追加領域は 63.75 → 270.94 MiB に増えた。共有なしで上限を 64 MiB に下げると inline が残った。ほかに共有なしの textured_lights、layered_sweep、sss_demo でも inline を維持した。同じ方式同士の微小な時間差は改善に数えない。

初回の選択費用は 15 条件で 7.39～19.47 秒（中央値 10.36 秒）、キャッシュ再利用時は 147～167 ms（中央値 158 ms）。混合照明のフル HD、共有なしの初回 19.08 秒を GPU 短縮分だけで回収する単純試算は約 16,800 枚。実際には固定方式でもコンパイル費用がかかる。共有ありの同シーンでキャッシュ使用時にも、12 枚の保存・再描画込みで 11.31 → 22.97 秒となる試行があった。選択基準は連続 GPU 処理で、連番出力全体の最短時間は保証しない。

[再実行の比較](../captures/wave-auto-study/recheck.csv) では線形 RGB のいずれかの成分の絶対差が 0.01 を超えた画素を数えた。全 30 試行中 3 試行で先頭フレームに限定して差が出た。混合照明の共有あり 9 画素（最大 0.216）、都市 28 画素（最大 0.184）、森林 1 画素（最大 0.058）。混合照明は自動側の再実行、都市は inline 側の再実行で差が縮小した。森林では 1.2 秒の再実行でも再現し、3.2 秒のウォームアップで inline 側が変化して最大差は 3.58e-7 になった。原因は未確定。先頭を含む元の結果を残し、完全一致は前提としない。

## DX12 の非同期 EXR 書き出し

`tools/render_sequence.ps1` に `-Exr -AsyncExr` を指定する。同期出力が既定。非同期版は Windows の DX12 用で、Vulkan は従来の同期版を使う。`-ExrWorkers` は保存スレッド数と未完了の保存件数の上限を兼ねる。1～8、既定 3。動画プレビューを作るときは `-FramesOnly` を外す。ffmpeg は EXR とプレビュー画像の保存が完了してから走る。

```powershell
./tools/render_sequence.ps1 -Scene mixed_lights -Seed 317 -StartFrame 7 `
  -Width 1920 -Height 1080 -Frames 12 -Samples 4 -ProductTile 16 -GpuTiming `
  -Exr -NoDenoise -FramesOnly -AsyncExr -ExrWorkers 3 -OutDir "$env:TEMP/async-demo"
```

同期比較では `-AsyncExr -ExrWorkers 3` を外し、別の新しい出力先を指定する。設定と実測の一覧は [comparison.csv](../captures/exr-stream-study/comparison.csv)。RTX 4070 Ti、mixed_lights、4 spp、開始フレーム 7、シード 317。時間はスクリプト開始から終了までで、シーン準備、コンパイル、EXR 保存待ちを含む。MP4 のエンコードは含まない。

| 比較条件 | 同期 | 非同期 | EXR 比較数 |
|---|---:|---:|---:|
| フル HD 12 枚、非同期を先に実行 | 12.070 秒 | 5.872 秒 | 12 |
| 同じ設定、同期を先に実行 | 12.401 秒 | 6.284 秒 | 12 |
| フル HD、保存 1 スレッド、同期は 1 行目を再使用 | 12.070 秒 | 11.115 秒 | 12 |
| 384×216、9 枚、paths、GPU 再描画計測あり | 4.943 秒 | 3.930 秒 | 9 |
| 384×216、8 枚、CPU OIDN と時間フィルタ、深度・モーション・ガイド | 10.419 秒 | 8.865 秒 | 48 |
| 193×107、5 枚 | 2.923 秒 | 2.785 秒 | 5 |
| 192×108、4 枚、反射・透過分離、デノイズなし | 8.665 秒 | 7.958 秒 | 24 |

上の全組で相対パスと枚数を照合し、展開後の float32 の最大絶対差は 0。フル HD で 3 スレッド時の平均は 12.236 秒から 6.078 秒へ 50.3% 短縮した。1 スレッドとの比較から、今回の改善には圧縮の並列化が大きく寄与した。短い連番の時間差は初期化や負荷で変わる。CUDA デノイズ併用時の速度と画素一致は未測定。

### 処理順とメモリ

* DX12 の描画リスト末尾で線形 UAV の出力面だけを読み戻し先 2 枚へ交互にコピーする。次の描画を投入してから前のスロットのフェンスを待つ。描画とコピーは同じ GPU キューを使う。GPU タイムスタンプはフレームスロット別に解決し、コピーと保存は GPU 描画時間に含めない。
* Python は名前付き共有メモリ 1 面分（全補助面込み）を用意する。パイプで受けた通番、絶対フレーム番号、バイト数、総枚数を照合し、配列にコピーしてから次の上書きを許可する。時間フィルタの履歴とプレビューはフレーム順に処理し、確定した画像を複製して保存スレッドに渡す。保存順は前後しうる。失敗時は終了コードを確認し、途中の EXR を完成した連番として扱わない。
* フル HD の float4 1 面は 31.64 MiB。読み戻し 2 枚、共有メモリ、受信側配列に計約 126.6 MiB、さらに RGB float32 の保存 3 件に約 71.2 MiB を使う試算。履歴、変換、圧縮用メモリは別途必要。複数の補助面があると前者は面数に比例する。中間 RGBA32F ファイルは作らず、単一面 12 枚で書き込みと再読み込みの合計 796,262,400 バイトを省く。GPU から CPU に渡すデータ量は同じ。
* `run.json` の `sequenceProcessMs` はレンダー開始直前から EXR 完了まで。事前のシーン生成、自動選択、後段の動画圧縮を除く。`renderProcessMs` は非同期時には変換側がレンダラーの終了を確認するまでの時間で、変換処理も重なる。`rawOutputIntervalMs` は中間ファイルがないため null。書き出しの比較には総時間または `sequenceProcessMs` を使う。

## 4K 連番の GPU 半精度変換と EXR 圧縮

DX12 の `-Exr -ExrHalf` は非同期書き出しを有効にし、保存用のカラーを GPU で IEEE binary16 に丸める。従来の `-Exr` と `-Exr -AsyncExr` は FP32 のまま。半精度時は PIZ・外側の保存ワーカー 1 本を既定にする。OpenEXR 内部の並列処理は最大 8 スレッドを使用する。画質の比較基準や大きな値の差分を扱う合成素材には FP32 を推奨する。

```powershell
./tools/render_sequence.ps1 -Scene mixed_lights -Seed 317 -StartFrame 7 `
  -Width 3840 -Height 2160 -Frames 12 -Samples 4 -ProductTile 16 -GpuTiming `
  -Exr -ExrHalf -NoDenoise -FramesOnly -OutDir "$env:TEMP/half-4k"
```

`-ExrCompression` は `piz`、`zip`、`zips`、`rle`、`none` から選択できる。選択した精度で可逆。FP32 は ZIP が既定。補助面にも同じ圧縮方式を使う。`-ExrWorkers` で 1～8 本に変更できる。HALF の直接保存には次のローカル依存を使った。未導入時は OpenCV で一時的に float32 へ展開して HALF を書くため、時間とメモリの実測値が変わる。`sequence.json` の `halfEncoder` で確認できる。

```powershell
python -m pip install --target tools/exr_runtime --no-deps --only-binary=:all: OpenEXR==3.5.5
```

### 転送と精度

- GPU の光輸送と履歴計算には従来の精度を使い、描画後の計算シェーダーで RGB を別々の連続領域へ詰める。2 画素ずつ 32 ビットで書き、奇数画素時は各色の末尾に 2 バイトの余白を置く。丸めは最近接・中間値は偶数。絶対値が 65504 を超える色や非有限値は保存エラーにする。その場合は新しい出力先で `-ExrHalf` を外す。小さな値はゼロに丸められることがある。
- 補助面なしの 4K は 132,710,400 → 49,766,400 バイト/枚。GPU 上の変換先として 47.46 MiB を追加する。法線分散が有効ならマーカーを 32 ビットのまま別に転送する。この場合は合計 82,944,000 バイト/枚。ほかの補助面も FP32 を維持する。転送量は `sequence.json` の `readbackBytesPerFrame` で確認できる。
- 読み戻した RGB はカラー EXR に直接渡す。デノイズやプレビューに必要なときだけ FP32 に展開する。デノイズ済みカラーは保存時に再び HALF に丸める。分離した透過光は合計色から反射を引くため、保存形式が FP32 でも合計色の丸めの影響が残る。検証したガラス分離設定で透過光の最大絶対差は 0.06244、CPU OIDN と時間フィルタ併用時の最終カラーは 0.15491。深度、モーション、法線、アルベド、ガラス ID、DXR 都市の法線分散は比較した全画素で一致した。

### 4K の測定結果

RTX 4070 Ti、mixed_lights、4 spp、シード 317、開始フレーム 7、デノイズと MP4 なし。別プロセスで実行し、順序を反転した 2 回の平均。スクリプト起動から全 EXR の保存終了までを測定した。所要時間には起動とシェーダー準備も含む。GPU タイムスタンプは変換前の描画までなので、書き出しの評価には使わない。

| 6 枚、精度・圧縮・外側ワーカー数 | 秒 | 作業セットのピーク MiB | ファイル合計 MiB |
|---|---:|---:|---:|
| FP32 ZIP 3 | 8.89 | 1916 | 537.04 |
| HALF PIZ 1 | 3.63 | 859 | 190.86 |
| HALF PIZ 3 | 5.22 | 891 | 190.86 |
| HALF ZIP 3 | 5.10 | 903 | 197.79 |
| HALF ZIPS 3 | 3.92 | 902 | 203.03 |
| HALF RLE 3 | 7.99 | 818 | 276.41 |
| HALF 無圧縮 3 | 4.67 | 810 | 284.97 |

作業セットは PowerShell 配下のプロセスの RSS 合計を約 40 ms 間隔で標本化したピーク。共有領域を重複計上し得る。VRAM の測定値ではない。プライベートバイトのピークは平均 2982 → 2137 MiB。速度差には OpenCV から OpenEXR へのエンコーダー変更、並列化、転送形式、圧縮率の効果が含まれる。CPU で基準を一度 HALF に丸めたものと全方式の展開結果は一致した。元の FP32 に対する線形 RGB の最大絶対差は 0.0625、相対 L2 誤差は 0.0104%。

追加の 12 枚では HALF PIZ 1 が 4.75 秒と 5.97 秒、FP32 ZIP 3 が 42.57 秒と 28.99 秒。FP32 側の時間が大きく変動した原因は未確定で、6 枚と同じ割合で時間が伸びるとは限らない。12 枚でも CPU 半精度基準との差は 0。元の FP32 からの最大絶対差は 0.11316、相対 L2 誤差は 0.0104%。

[6 枚の試行別 CSV](../captures/exr-half-study/comparison.csv) と [12 枚の追加試験](../captures/exr-half-study/long.csv) を参照。再測定には Python の psutil と PowerShell 7 を使用する。指定先には EXR も残すため、新しい空き容量のあるパスを指定する。

```powershell
python tools/benchmark_exr.py "$env:TEMP/half-study" --shell (Get-Process -Id $PID).Path --codecs piz zip none rle zips
```

## DX12 の専用コピーキューで EXR を読み戻す

`-ExrCopyQueue` を指定すると DX12 の非同期出力が有効になり、レンダリング後のデータ転送を COPY キューへ送る。既定は従来の DIRECT キュー。GPU で転送が重なっても圧縮や保存に時間がかかる場合があるため、書き出し時間を重視するときは同じシーンで比較して選ぶ。

```powershell
./tools/render_sequence.ps1 -Scene environment_lights -Width 3840 -Height 2160 `
  -Frames 48 -Samples 16 -StartFrame 7 -Seed 317 -ProductTile 16 `
  -Exr -ExrHalf -ExrCopyQueue -GpuTiming -NoDenoise -FramesOnly `
  -OutDir "$env:TEMP/copy-4k"
```

FP32 には `-Exr -ExrCopyQueue` を使う。同期版への切り替えは `-ExrHalf`、`-ExrCopyQueue`、`-AsyncExr`、`-VerifyExrCopy` を外す。専用キューは Vulkan では使用できない。既存の DX12 バイナリは Release ビルドを更新してから使う。

### キュー間の同期とメモリ

- 描画キューでフレーム n を転送専用の GPU バッファに確定し、COMMON で引き渡す。コピーキューは描画フェンスを GPU 上で待ち、読み戻し用バッファへ転送する。描画キューは別のスロットで次のフレームを進める。スロットを 2 組持ち、CPU はコピー完了後に前の結果を読み、最後の 1 枚も回収する。コピーコマンドリストは各スロットで再利用する。
- HALF は GPU の変換先を兼用する。カラー 1 面では 512 画素ごとに 4 バイトの検査結果を付ける。端の余りも検査し、未完了マーカーや非有限値、範囲超過を検出する。法線分散は別の FP32 領域で検証する。4K の転送量は 49,766,400 → 49,831,200 バイト/枚。追加の GPU バッファ容量は 4K 約 47.6 MiB、5K 約 84.6 MiB。補助面のない FP32 は 2 枚の退避先が必要で、4K 約 253 MiB、5K 約 450 MiB 増える。いずれも割り当てのアラインメントを除いた試算。補助面がある場合、その転送サイズ 2 枚分も増える。
- HALF のカラーだけを 2 枚以上、保存 1 ワーカー、デノイズ・プレビューなしで書き出す場合は共有メモリも 2 面にする。Python 側がこの領域を直接参照し、前の圧縮完了後に再利用を許可する。これで 4K 1 枚につき 49,766,400 バイトの CPU 側画像コピーを 1 回省く。履歴や補助面がある場合は所有権を分けるため従来のコピーを残す。`sequence.json` の `sharedColorViews`、`gpuCheckedGroups`、`readbackBytesPerFrame` を確認できる。

### 測定と検証

`-GpuTiming` を付けると対応 GPU で `frame_transfer_gpu.csv` を生成する。`run.json` の `exrTransferTiming` で有無が分かる。両キューの時刻を GetClockCalibration と周波数で同じ CPU 時間軸へ近似変換した。コピー計測に対応しない機器でも専用キュー出力は使用可能。参考資料は Microsoft の [タイムスタンプ計測](https://learn.microsoft.com/en-us/windows/win32/direct3d12/timing) と [リソースの状態遷移](https://learn.microsoft.com/en-us/windows/win32/direct3d12/using-resource-barriers-to-synchronize-resource-states-in-direct3d-12)。

```powershell
python tools/benchmark_exr.py "$env:TEMP/queue-bench" --shell (Get-Process -Id $PID).Path `
  --compare-copy --scene environment_lights --width 3840 --height 2160 --samples 16 --frames 48 --rounds 2
```

`--compare-copy` は両方式とも HALF PIZ、保存ワーカー 1 本。2 回目は実行順を反転する。psutil を使い、各試行は新しい出力先に EXR を残す。比較対象がバイト単位で異なる場合は展開した値を比較する。`overlapPct` は転送 n と描画 n+1 の重なった時間の合計を転送時間合計で割った推定値で、最後の転送は除外する。時刻較正の誤差やクロックの変動を含む。`exrMedianMs`、`exrP95Ms`、`exrMaxMs` は EXR の最終更新時刻から求めた保存間隔で、物理ディスク単体の待ち時間は特定できない。

`-VerifyExrCopy` は専用キューを有効にし、同一フレームの GPU 転送元を両キューで別々に読み戻して全バイトを照合する。相違があれば書き出しを失敗扱いにする。読み戻し先を 2 枚追加し、転送も 2 回行うので性能測定からは外す。この検査は転送区間が対象で、異なるレンダー実行間の再現性や EXR 圧縮は別途検証する。

### 4K・5K 測定例

RTX 4070 Ti、environment_lights、16 spp、シード 317、開始フレーム 7、非同期 HALF PIZ、保存ワーカー 1 本。デノイズと動画エンコードなし。起動から最後の EXR 保存終了までの実時間。最初の 2 組は実行順を反転し、3 組目は比較ツールによる再測定。専用キュー側は GPU の異常値検査と共有メモリの直接参照も有効。

| 解像度・枚数 | 試行 | 従来 秒 | 専用 秒 | 転送中央値 ms | 重なり率 | EXR が同一の枚数 |
|---|---|---:|---:|---:|---:|---:|
| 3840×2160・48 | 1 | 12.66 | 10.63 | 3.60 | 99.7% | 27 |
| 同上 | 2 | 34.13 | 43.47 | 2.93 | 50.1% | 47 |
| 同上 | 3 | 83.75 | 67.02 | 1.91 | 34.2% | 48 |
| 5120×2880・24 | 1 | 8.66 | 43.01 | 3.40 | 78.8% | 24 |
| 同上 | 2 | 8.57 | 25.53 | 3.40 | 57.3% | 24 |
| 同上 | 3 | 7.06 | 7.26 | 3.39 | 100% | 24 |

4K は 3 組中 2 組で短縮し、5K では 3 組とも総時間が増えた。5K の 3 組目は出力間隔の中央値が 171.4 → 165.0 ms に短縮した。5K の 1 組目では専用キューの保存間隔が最大 20.85 秒に達した。原因は未特定。総時間の変動は転送中央値よりはるかに大きく、転送の重なり率から長時間の速度を推定することはできない。現状は明示指定でのみ利用する。

4K の最初の 2 組では再レンダーに画素差があり、最大絶対差は 8.81 と 6.29。従来版同士でも 1 枚で最大 6.29 の差を確認した。原因は未確定。別の mixed_lights、DXR 都市などで同一の転送元を使った二重読み戻しは、4K・5K・FP32・モーション・Wavefront・単一フレームを含む全 41 枚で一致した。

- [最初の 2 組](../captures/copy-queue-study/paired.csv)、[再測定 4K](../captures/copy-queue-study/retest4k/comparison.csv)、[再測定 5K](../captures/copy-queue-study/retest5k/comparison.csv)、[従来版同士](../captures/copy-queue-study/repeat.csv)、[同一フレームの転送検証](../captures/copy-queue-study/verified.csv)。
- [共有メモリ直接参照の導入前の長めの試行](../captures/copy-queue-study/comparison.csv) は 4K 1 spp 96 枚と 5K 4 spp 36 枚を各 2 組。全 264 組でファイルが一致した。保存間隔の最大値が 34 秒を超える試行も含む。

## 専用コピーキューの読み戻しを別スレッドで処理する

DX12 の EXR 連番で `-ExrPipeline` を付けると、専用コピーキューと非同期 EXR 保存が有効になる。従来の `-ExrCopyQueue` は 2 枚方式のまま。3 枚方式は一時的な待ちを吸収するための実験用オプション。すでに GPU 転送が描画に隠れている場合や、圧縮・書き込みが継続的に遅い場合は、メモリを増やしても速くならない。

```powershell
./tools/render_sequence.ps1 -Scene environment_lights -Width 3840 -Height 2160 `
  -Frames 96 -Samples 4 -Seed 317 -StartFrame 7 -ProductTile 16 `
  -Exr -ExrHalf -ExrPipeline -GpuTiming -NoDenoise -FramesOnly `
  -OutDir "$env:TEMP/pipeline-4k"
```

### 変更点と費用

- 描画スレッドは転送を投入して、確定したフレーム番号を 1 本の読み戻しスレッドに順番に渡す。空き枠がある間は、圧縮側の応答、フェンス完了、共有領域へのコピーを待たずに次を提出できる。最大 3 枚。待ち合わせには [ID3D12Fence::SetEventOnCompletion](https://learn.microsoft.com/en-us/windows/win32/api/d3d12/nf-d3d12-id3d12fence-seteventoncompletion) の同期待ちを使い、描画スレッドのイベントと分ける。
- 受け渡しが完了した枠だけを再利用し、例外・パイプ切断時は待機中の提出側へ通知する。最終フレームを回収してから計測用の再描画に移る。Python 側の共有領域数と時間方向フィルタの処理順は従来どおり。
- 2 枚方式と比べて、転送元の GPU バッファと CPU 読み戻し先が 1 面ずつ増える。補助面なし HALF では 4K で各 47.52 MiB、5K で各 84.48 MiB。合計は約 95.0 / 169.0 MiB 増える。これはバッファサイズの試算で、プロセスの RSS とは異なる。補助面や二重読み戻し検証にはさらに領域が必要。
- `-ExrThreads` は OpenEXR ライブラリ内部の圧縮スレッド上限（1～64、論理 CPU 数まで）。同時に保存を担当する `-ExrWorkers` と別に指定する。3 枚方式の HALF PIZ は 800 万画素以上で 12、1400 万画素以上で 16、その他は従来どおり 8。OpenCV へのフォールバックでは適用しない。`sequence.json` の `exrThreads` を参照。単一画像の反復圧縮で 4K は 8 本で 60.0 ms、12 本で 51.8 ms、5K は 8 本で 97.5 ms、16 本で 71.0 ms。各 4 回の中央値から選んだ暫定値。メモリ上の Python BytesIO へ先に圧縮する案は、8 本で 100.2 / 146.4 ms に延びたため採用しなかった。

### 待ち時間の読み方

`frame_publisher.csv` は処理枚数、枠数、提出時の空き待ち回数、累積待ち時間。専用キューと `-GpuTiming` の併用時は 2 枚方式でも `frame_handoff.csv` が出る。

| 列 | 意味 |
|---|---|
| slot_wait_ms | 3 枚方式で描画スレッドが空き枠を待った時間。2 枚方式ではこの待ち合わせを使わず 0 |
| receiver_wait_ms | 共有メモリを再利用できるという変換側の応答を待った時間 |
| fence_wait_ms | コピー完了の CPU 側の待ち。先行する描画の完了待ちを含み得る |
| host_copy_ms | Map、共有領域への転送、Unmap の経過時間 |

各値はミリ秒。異なるスレッドの待ち時間には重なりがあり、足して総時間にはできない。GPU 自体のコピー時間は `frame_transfer_gpu.csv` で確認する。

```powershell
python tools/benchmark_exr.py "$env:TEMP/pipeline-test" --shell (Get-Process -Id $PID).Path `
  --scene environment_lights --compare-pipeline --width 3840 --height 2160 --samples 4 --frames 96 --rounds 2 --exr-threads 12
```

両方式で同じ圧縮スレッド数を使う測定例。`--exr-threads` を省くと各方式の既定値を使う。2 回目は順序を反転する。全 EXR の保存が終わるまでの総時間、出力間隔、転送と描画の重なり、先行処理の待ち時間、画素差を `comparison.csv` に保存する。出力先に連番が残るため容量に注意。上の例では 4 試行合計で約 13.7 GB を使用した。

### 測定例

RTX 4070 Ti、4 spp、HALF PIZ、保存ワーカー 1、デノイズなし。数値は起動から保存終了までの秒数（2 枚 → 3 枚）。2 回目は実行順を逆にした。

| シーン | サイズ・枚数 | 圧縮スレッド | 1 回目 | 2 回目 |
|---|---|---|---|---|
| environment_lights | [4K × 96](../captures/exr-pipeline-study/burst4k/comparison.csv) | 12 固定 | 6.99 → 50.65 | 18.36 → 6.99 |
| environment_lights | [5K × 48](../captures/exr-pipeline-study/burst5k/comparison.csv) | 16 固定 | 5.91 → 41.53 | 18.75 → 18.00 |
| layered_sweep | [4K × 32](../captures/exr-pipeline-study/checked4k/comparison.csv) | 8 → 12 | 7.84 → 7.51 | 7.33 → 7.54 |
| layered_sweep | [5K × 24](../captures/exr-pipeline-study/checked5k/comparison.csv) | 8 → 16 | 8.85 → 9.50 | 9.63 → 9.35 |

5K の固定条件で GPU 転送時間のうち描画と重なる割合は 11.5% → 20.1%、14.4% → 33.3%。一方で 4K 固定の 3 枚方式の初回は受信側の応答待ちだけで累積 47.4 秒。圧縮とストレージ等の影響は分離できていない。塗装シーンは元からほぼ全転送が描画と重なった。初期の圧縮設定を含む全 848 組で EXR はバイト一致。長尺での安定した短縮は未確認のため、対象環境で総時間を比較して選ぶ。

## 専用コピーキューと並列 EXR 保存の共有メモリ

`-Exr -ExrHalf -ExrPipeline -ExrWorkers 2 -NoDenoise -FramesOnly` で、補助面・分散・プレビューなしの複数フレームを扱う場合、共有領域を 3 面にする。2 本の保存処理が同じ領域を直接参照し、次の 1 面を読み戻しに使う。最古の保存が完了してからその面を再利用する。1 本なら従来の 2 面、条件外なら複製を使う。実際の選択は sequence.json の sharedColorViews と sharedSlots で確認できる。

従来の 2 本時と比べ、受信側の RGB16F 配列の複製を毎フレーム 1 回省く。4K で 49,766,400 バイト、5K で 88,473,600 バイト。GPU 転送量は同じ。共有領域 2 面分が増える代わりに、保存中の独立した配列を持たずに済む。圧縮ライブラリの内部メモリは別途必要。

検証時は `-VerifyExrCopy` を追加する。共有参照時は GPU の二重読み戻し照合に加え、圧縮投入前に複製した画像と EXR の復号画素を比較する。検証に伴う時間とメモリが増える。5K 26 枚で両方とも一致した（[検証記録](../captures/exr-shared-study/check/sequence.json)）。

### 同じ GPU パイプラインで保存ワーカー数を比較する

```powershell
python tools/benchmark_exr.py "$env:TEMP/writers-4k" --shell (Get-Process -Id $PID).Path --scene environment_lights --compare-writers --width 3840 --height 2160 --frames 48 --samples 4 --rounds 2 --exr-threads 12
```

HALF PIZ、4 spp、総時間は秒。2 回目は実行順を反転。GPU の 3 枚方式を固定し、保存ワーカー 1 本 → 2 本で比較した。

| 解像度 | 圧縮スレッド上限 | 1 回目 | 2 回目 | EXR バイト一致 |
|---|---:|---:|---:|---:|
| [4K × 48](../captures/exr-shared-study/writers/3840/comparison.csv) | 12 | 5.02 → 48.40 | 4.84 → 29.76 | 96/96 |
| [5K × 24](../captures/exr-shared-study/writers/5120/comparison.csv) | 16 | 39.08 → 45.45 | 41.54 → 22.32 | 41/48 |

別途 `--compare-pipeline --queue-workers 2` で GPU 側 2 枚と 3 枚を比較した場合は [4K](../captures/exr-shared-study/3840/comparison.csv) で 64/64、[5K](../captures/exr-shared-study/5120/comparison.csv) で 33/40 が一致。5K では同一方式の再描画間でも画素差が生じた。原因は未特定。総時間のばらつきが大きく、長尺で安定した短縮を確認できていないため HALF の既定は 1 本。

## EXR 専用の画面提示省略モード

DX12 のオフライン連番に `-ExrNoPresent` を指定すると `-ExrPipeline` と専用コピーキューが有効になる。`-Exr` が必要。通常の表示や既存の既定値は変更しない。

```powershell
./tools/render_sequence.ps1 -Scene environment_lights -Width 3840 -Height 2160 -Frames 48 -Samples 4 -Exr -ExrHalf -ExrNoPresent -GpuTiming -NoDenoise -FramesOnly -OutDir "$env:TEMP/offline-exr"
python tools/benchmark_exr.py "$env:TEMP/present-ab" --shell (Get-Process -Id $PID).Path --scene environment_lights --compare-present --width 3840 --height 2160 --frames 24 --samples 4 --rounds 2
```

フルスクリーン描画と光子パスの表示用色書き込みをマスクする。HDR は独立した UAV に出力する。コピーキューへの投入が成功した収録フレームでは Present とその直後の追加 Signal を省く。描画側のアロケータはコピー開始条件に使う描画フェンスで保護し、転送元の再利用は従来どおりコピー完了と受け渡しまで待つ。スワップチェーンの確保と状態遷移は残る。frame_publisher.csv の skipped_presents は提示を省いた実数。比較ツールは指定時に全収録枚数との一致を検査する。

### 短い連番での比較

environment_lights、4 spp、HALF PIZ、保存 1 本、タイル 16。両方とも専用キュー 3 枚方式。総時間はプロセス起動から保存終了までの秒数で、表示あり → 省略の順に記載。2 回目は実行順を反転した。

| サイズ | 1 回目 | 2 回目 | EXR バイト一致 |
|---|---:|---:|---:|
| [4K × 24](../captures/exr-present-study/mask/3840/comparison.csv) | 4.61 → 4.05 | 36.68 → 4.00 | 48/48 |
| [5K × 16](../captures/exr-present-study/mask/5120/comparison.csv) | 4.69 → 4.20 | 6.46 → 4.04 | 32/32 |

[5K の同一描画検証](../captures/exr-present-study/verify/sequence.json)でも全 18 枚で両キューの読み戻しと保存後の画素が一致。表示用書き込みを残した予備比較では [5K](../captures/exr-present-study/5120/comparison.csv) の別描画 48 組中 3 組に差があり、原因は未特定。最終版も転送と描画の重なりは 5K 初回で 44.0% → 42.1%、2 回目で 34.3% → 54.5% と変動。長い出力待ちが混在し、長尺の持続性能や各変更単独の効果は未確認。

## 低サンプル映像の画質研究

[サンプル配置・経路変異・集光・分散・グリント・ニューラルキャッシュの実験と比較ページ](quality-study.md)
