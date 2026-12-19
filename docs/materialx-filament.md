# MaterialX / Filament の参照メモ

汎用レンダラ（`docs/generic-renderer.md`）の材質・リアルタイム層を設計するとき、
MaterialX と Google Filament から何を借り、何を借りないかを整理する。

## MaterialX: 材質データ/シェーディングモデルの参照

役割は「材質とは何か」の仕様と相互運用。レンダラ本体ではない。

### 実装した小実験（2026-12）

- `tools/mtlx_material.ps1`: `.mtlx` から `surfacematerial` → `surfaceshader` を解決し、
  ShaderLab の材質スキーマ（`albedo` / `metal` / `rough` / `emission` /
  `emissionStrength`）へ変換する PowerShell ツール。外部依存なし。
- 対応シェーダー: `standard_surface`、`open_pbr_surface`、`gltf_pbr`。
- 対応ノードグラフ: `constant` / `input` / `output` と、定数・スカラー混在の
  `multiply` / `add` / `mix` / `clamp` / `convert`。接続は `nodename` と
  `nodegraph` + `output` の両方。
- `scenes/mtlx_still_life.json` は JSON の材質を
  `{ "materialx": "materials/copper.mtlx" }` のように参照する例。JSON 側に
  `albedo` などを書けば MaterialX の値を上書きできる。
- `tools/validate_scene.ps1` は MaterialX の解決結果を検査し、未対応入力
  （transmission / coat / sheen など）を WARN に出す。
  `tools/gen_scene.ps1` は解決後の値を `scene_generated.hlsl` へ書き出す。

### 変換の対応

| MaterialX | 変換先 | 備考 |
|---|---|---|
| `standard_surface.base * base_color` | `albedo` | 既定 base=1, base_color=(0.8,0.8,0.8) |
| `standard_surface.metalness` | `metal` | 0..1 にクランプ |
| `standard_surface.specular_roughness` | `rough` | 0..1 にクランプ |
| `standard_surface.emission + emission_color` | `emission = emission_color`, `emissionStrength = emission` | `emission == 0` なら emission を 0 に畳む |
| `open_pbr_surface.base_weight * base_color` | `albedo` | |
| `open_pbr_surface.base_metalness` | `metal` | |
| `open_pbr_surface.specular_roughness` | `rough` | |
| `open_pbr_surface.emission_color + emission_luminance` | `emission = emission_color`, `emissionStrength = emission_luminance` | 既定 emission_luminance=0 |
| `gltf_pbr.base_color / metallic / roughness / emissive` | `albedo / metal / rough / emission` | emissionStrength=1 |

現時点のスキーマに無い入力（specular IOR、transmission、coat、sheen、
anisotropy、薄膜など）は無視し、WARN を出す。

### 検証

- `tools/validate_scene.ps1`: `scenes/still_life.json` と
  `scenes/mtlx_still_life.json` の両方が 0 warning。
- `tools/gen_scene.ps1` の出力は、両シーンでコメント内のファイル名以外完全一致
  （MaterialX 経由でも同じ `GenMaterial` 定数になる）。
- `31_generic_path.hlsl` を DXC で DXIL / SPIR-V の両方へコンパイル成功。
- 480×300、1 フレームのヘッドレスキャプチャで、両シーンの PNG は SHA-256 一致。

### まだ借りていない部分

- MaterialX 標準のコード生成は GLSL/OSL/MDL 向けで HLSL 生成器は無い。
  ノードグラフ→HLSL の本格生成は、テクスチャ（`image`/`tiledimage`）、
  UV/法線、ノードの型解決を含めて別途作る。今回のツールは定数評価のサブセット。
- `shaders/lib` の物理カメラ/大気/ボリュームや 27/30/31 のパストレースは
  MaterialX の守備範囲外。材質パラメータの上流だけを MaterialX に寄せる。

## Google Filament: リアルタイム描画/マテリアルコンパイルの参照

Filament はモバイル〜デスクトップ向けのリアルタイム PBR レンダラ。
GLSL 系バックエンド（OpenGL / Vulkan / WebGPU など）中心で、D3D12 は対象外。
このリポジトリは HLSL のみ（DXC で DXIL / SPIR-V）なので、そのまま組み込まず
仕様とアルゴリズムを HLSL 側へ写す参照にする。ライセンスは Apache-2.0。

### すぐ合わせられる点

- **PBR パラメータの意味**: Filament の reflectance→誘電体 F0 は
  `0.16 * reflectance^2`（既定 reflectance=0.5 で 0.04）。31 の
  `f0 = lerp(0.04, albedo, metal)` の 0.04 はこれと一致する。
- **粗さ**: Filament は知覚的な roughness を内部で `alpha = roughness^2` に
  変換する。31 の `D_GGX` は `a = rough^2; a2 = a*a` で同じ変換を使っている。
- **材質スキーマ**: baseColor / metallic / roughness / reflectance / emissive /
  normal / AO に加え、clearcoat / sheen / anisotropy / transmission / IOR を
  持つ。OpenPBR の入力名と対応付けるときの語彙として使える。

### 段階5（リアルタイム/デノイズ/時間蓄積）で参照する点

- マテリアル定義（`.mat`）のテンプレート＋定数/ uniform＋バリアント特化を
  コンパイルしてシェーダーを量産する設計。HLSL 版のマテリアルテンプレート＋
  パーミュテーション＋ホットリロードの参考にする。
- フレームグラフ、フラスタム/クラスタライト、CSM/影、HDR ポスト、
  トーンマップ（ACES / AgX / PBR Neutral）、ブルーム、TAA、SSAO、半透明。
- パストレース・多重散乱ボリューム・薄レンズカメラは Filament の強みではない。
  4本柱の参照は既存の 27/30/31 と `shaders/lib/`、文献側に残す。

### 参考リンク

- MaterialX: https://materialx.org/ /
  https://github.com/AcademySoftwareFoundation/MaterialX
- OpenPBR: https://openpbr.aswf.io/
- Filament: https://github.com/google/filament /
  https://google.github.io/filament/Materials.html /
  https://google.github.io/filament/Filament.md.html
