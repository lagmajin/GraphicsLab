"""Local Studio launcher. The bake runs in a separate process from Tk."""
import argparse
from pathlib import Path
import subprocess
import sys
import webbrowser
import tkinter as tk
from tkinter import ttk, messagebox

from scenes import (ROOT, LIMITS, MATERIALS, SCENES, SAND_KEYS, SNOW_KEYS,
                    SNOW_MATERIALS, defaults, clip_name)

SCENE_LABELS = ('移動する注ぎ口', '砂柱の崩落', '半円の障害物', '向かい合う噴流')
MATERIAL_LABELS = ('乾いた砂', 'さらさらした砂', '角ばった砂', '湿った砂',
                   '新雪', '圧雪', '湿雪')
LABELS = dict(friction='内部摩擦', cohesion='粘着力', floor='床の摩擦',
              gravity='重力', radius='障害物の半径', mu='剛性 μ',
              **{'lambda': '体積弾性 λ'}, compression='圧縮限界',
              tension='引張限界')


class Lab:
    def __init__(self, root):
        self.root = root
        root.title('ShaderLab   /   2D MLS-MPM')
        box = ttk.Frame(root, padding=22)
        box.grid(sticky='nsew')
        root.columnconfigure(0, weight=1)
        box.columnconfigure(1, weight=1)
        ttk.Label(box, text='砂と雪の実験室', font=('Yu Gothic UI', 17, 'bold')).grid(
            row=0, column=0, sticky='w', columnspan=2)
        ttk.Label(box, text='12 秒   /   60 fps').grid(row=0, column=2, sticky='e')

        def combo(row, title, items):
            ttk.Label(box, text=title).grid(row=row, column=0, sticky='w', padx=(0,18))
            widget = ttk.Combobox(box, state='readonly', values=items, width=32)
            widget.grid(row=row, column=1, columnspan=2, sticky='ew', pady=5)
            if items:
                widget.current(0)
            return widget

        self.scene = combo(1, 'シーン', SCENE_LABELS)
        self.material = combo(2, '材料', MATERIAL_LABELS)
        self.values = {}
        self.scales = {}
        for row, (key, (lo, hi)) in enumerate(LIMITS.items(), 3):
            ttk.Label(box, text=LABELS[key]).grid(row=row, column=0, sticky='w')
            value = tk.DoubleVar()
            self.values[key] = value
            scale = tk.Scale(box, from_=lo, to=hi, resolution=.001 if key == 'gravity' else .01,
                             variable=value, orient='horizontal', length=260, showvalue=False,
                             highlightthickness=0)
            scale.grid(row=row, column=1, sticky='ew', pady=4)
            ttk.Label(box, textvariable=value, width=7, anchor='e').grid(row=row, column=2)
            self.scales[key] = scale
        self.scene.bind('<<ComboboxSelected>>', self.choose_scene)
        self.material.bind('<<ComboboxSelected>>', self.choose_material)
        self.name = tk.StringVar()
        ttk.Label(box, text='保存名').grid(row=12, column=0, sticky='w')
        ttk.Entry(box, textvariable=self.name).grid(row=12, column=1, columnspan=2, sticky='ew', pady=8)
        self.choose_material()
        self.bake = ttk.Button(box, text='軌道を計算して保存', command=self.start)
        self.bake.grid(row=13, column=0, columnspan=3, sticky='ew')
        self.progress = ttk.Progressbar(box, maximum=720)
        self.progress.grid(row=14, column=0, columnspan=3, pady=(12,4), sticky='ew')
        self.status = tk.StringVar(value='各条件はグリッド単位です。')
        ttk.Label(box, textvariable=self.status, wraplength=400).grid(
            row=15, column=0, columnspan=3, sticky='w', pady=(0,12))
        self.saved = combo(16, '保存した軌道', ())
        self.backend = combo(17, '描画', ('Vulkan', 'DX12'))
        ttk.Button(box, text='選択した軌道を再生', command=self.play).grid(
            row=18, column=0, columnspan=3, sticky='ew', pady=(8,0))
        self.other = combo(19, '比較する軌道', ())
        self.compare = ttk.Button(box, text='2 条件をブラウザーで比較', command=self.compare_saved)
        self.compare.grid(row=20, column=0, columnspan=3, sticky='ew', pady=(4,0))
        self.slab = ttk.Button(box, text='別実験　2D と薄層 3D の砂柱を計算', command=self.start_slab)
        self.slab.grid(row=21, column=0, columnspan=3, sticky='ew', pady=(10,0))
        self.snow_slab = ttk.Button(box, text='別実験　2D と薄層 3D の雪柱を計算', command=self.start_snow_slab)
        self.snow_slab.grid(row=22, column=0, columnspan=3, sticky='ew', pady=(4,0))
        self.snow3d = ttk.Button(box, text='別実験　高解像度 3D 雪 MPM を計算', command=self.start_snow3d)
        self.snow3d.grid(row=23, column=0, columnspan=3, sticky='ew', pady=(4,0))
        self.refresh()

    def start_slab(self, material='sand'):
        folder = ROOT/'build'
        folder.mkdir(exist_ok=True)
        script = Path(__file__).with_name('slab.py')
        name = 'snow-slab' if material == 'snow' else 'slab'
        button = self.snow_slab if material == 'snow' else self.slab
        label = '別実験　2D と薄層 3D の雪柱を計算' if material == 'snow' else '別実験　2D と薄層 3D の砂柱を計算'
        args = [sys.executable, str(script)]
        if material == 'snow':
            current = tuple(MATERIALS)[self.material.current()]
            args += ['--material', 'snow', '--preset', current if current in SNOW_MATERIALS else 'powder',
                     '--name', name]
        with (folder/(name+'.log')).open('wb') as log:
            job = subprocess.Popen(args, cwd=ROOT, stdout=log, stderr=subprocess.STDOUT)
        button.configure(state='disabled', text=('雪柱' if material == 'snow' else '砂柱') + 'を比較中…　厚み 3 セル・条件固定')

        def done():
            if job.poll() is None:
                self.root.after(500, done)
                return
            button.configure(state='normal', text=label)
            if job.returncode:
                messagebox.showerror('薄層 3D', f'build/{name}.log を確認してください。')
            else:
                webbrowser.open((folder/(name+'.html')).as_uri())
        done()

    def start_snow_slab(self):
        self.start_slab('snow')

    def start_snow3d(self):
        folder = ROOT/'build'
        folder.mkdir(exist_ok=True)
        current = tuple(MATERIALS)[self.material.current()]
        preset = current if current in SNOW_MATERIALS else 'powder'
        args = [sys.executable, str(Path(__file__).with_name('bake3d.py')),
                '--preset', preset, '--name', 'snow3d']
        log_path = folder/'snow3d.log'
        with log_path.open('wb') as log:
            job = subprocess.Popen(args, cwd=ROOT, stdout=log, stderr=subprocess.STDOUT)
        label = '別実験　高解像度 3D 雪 MPM を計算'
        self.snow3d.configure(state='disabled', text='高解像度 3D 雪を計算中…　GPU')

        def done():
            if job.poll() is None:
                self.root.after(500, done)
                return
            self.snow3d.configure(state='normal', text=label)
            if job.returncode:
                messagebox.showerror('3D 雪 MPM', 'build/snow3d.log を確認してください。')
            else:
                webbrowser.open((folder/'snow3d.html').as_uri())
        done()

    def choose_scene(self, event=None):
        scene = SCENES[self.scene.current()]
        material = tuple(MATERIALS)[self.material.current()]
        self.name.set(scene+'-'+material)
        self.scales['radius'].configure(state='normal' if scene == 'dome' else 'disabled')

    def choose_material(self, event=None):
        material = tuple(MATERIALS)[self.material.current()]
        settings = defaults(material)
        for key, value in settings.items():
            if key in self.values:
                self.values[key].set(value)
        active = SNOW_KEYS if settings['model'] == 'snow' else SAND_KEYS
        for key, scale in self.scales.items():
            scale.configure(state='normal' if key in active else 'disabled')
        self.choose_scene()

    def refresh(self, selected=''):
        clips = sorted(p.stem for p in (ROOT/'build').glob('*.mpm'))
        self.saved.configure(values=clips)
        self.other.configure(values=clips)
        if clips:
            self.saved.set(selected if selected in clips else clips[0])
            if self.other.get() not in clips or self.other.get() == self.saved.get():
                self.other.set(next((name for name in clips if name != self.saved.get()), ''))

    def compare_saved(self):
        names = [self.saved.get(), self.other.get()]
        if not all(names) or names[0] == names[1]:
            messagebox.showerror('比較', '同じシーンの異なる軌道を 2 件選んでください。')
            return
        script = Path(__file__).with_name('compare.py')
        log_path = ROOT/'build/comparison.log'
        with log_path.open('wb') as log:
            job = subprocess.Popen([sys.executable, str(script), *names], cwd=ROOT,
                                   stdout=log, stderr=subprocess.STDOUT)
        self.compare.configure(state='disabled', text='比較中…')

        def done():
            if job.poll() is None:
                self.root.after(250, done)
                return
            self.compare.configure(state='normal', text='2 条件をブラウザーで比較')
            if job.returncode:
                messagebox.showerror('比較', '同じシーンの MPM2/MPM3 軌道を選んでください。詳細は build/comparison.log を確認してください。')
            else:
                webbrowser.open((ROOT/'build/comparison.html').as_uri())
        done()

    def arguments(self):
        scene = SCENES[self.scene.current()]
        material = tuple(MATERIALS)[self.material.current()]
        settings = defaults(material)
        active = SNOW_KEYS if settings['model'] == 'snow' else SAND_KEYS
        args = ['--name', clip_name(self.name.get()), '--scene', scene,
                '--material', material]
        for key in active:
            if key != 'radius' or scene == 'dome':
                args.extend(['--'+key, str(self.values[key].get())])
        return args

    def start(self):
        try:
            args = self.arguments()
        except argparse.ArgumentTypeError:
            messagebox.showerror('保存名', '半角英小文字、数字、-、_ を使い、48 文字以内で入力してください。')
            return
        self.active = self.name.get()
        target = ROOT/'build'/(self.active+'.mpm')
        if target.exists() and not messagebox.askyesno('上書き', f'{target.name} を再計算しますか？'):
            return
        target.parent.mkdir(exist_ok=True)
        self.log = target.with_suffix('.log')
        with self.log.open('wb') as log:
            self.process = subprocess.Popen([sys.executable, str(Path(__file__).with_name('bake.py')), *args],
                                            cwd=ROOT, stdout=log, stderr=subprocess.STDOUT)
        self.bake.configure(state='disabled')
        self.progress['value'] = 0
        self.poll()

    def poll(self):
        result = self.process.poll()
        for line in self.log.read_bytes().splitlines():
            fields = line.split()
            if fields and fields[0].isdigit():
                self.progress['value'] = int(fields[0])
        if result is None:
            self.status.set(f'{self.active} を計算中   {int(self.progress["value"])} / 720')
            self.root.after(500, self.poll)
            return
        self.bake.configure(state='normal')
        if result:
            self.status.set(f'計算に失敗しました。build/{self.log.name} を確認してください。')
        else:
            self.refresh(self.active)
            self.status.set(f'{self.active} を保存しました。')

    def play(self):
        exe = ROOT/'build/Release/shaderlab.exe'
        if not exe.is_file():
            messagebox.showerror('ShaderLab', '先に build.ps1 を実行してください。')
            return
        if self.saved.get():
            args = [str(exe), '--sand', '--studio', '--mpm', '--clip='+self.saved.get()]
            if self.backend.get() == 'Vulkan':
                args.append('--vulkan')
            subprocess.Popen(args+['shaders/examples/03_sand.hlsl'], cwd=ROOT)


if __name__ == '__main__':
    window = tk.Tk()
    Lab(window)
    window.mainloop()
