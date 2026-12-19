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
- 水の検証シーンは `scenes/water_showcase.json`。`tools/make_water_scene.ps1` が
  ガラスコップ（外壁/底面/縁/内壁/内底の閉じたメッシュ）と水（ガラス内壁から
  1.8 mm の空気層を挟んだ閉じた円柱、上面は壁に向かって立ち上がるメニスカス）を
  glTF で生成する。`ocean` 型は y=0 の
  平面交差に複数の方向波（Gerstner 近似の法線摂動、距離で高周波をフェード）を
  加え、誘電体として空の映り込み・太陽グリット・海底への屈折と吸収を描く。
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