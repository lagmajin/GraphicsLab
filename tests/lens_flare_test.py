import re
import unittest
import numpy as np
from tools.lens_profile import compile_profile
from tools.photo_lens import prescription


def compile_lens(name='gauss',**kwargs):
    return compile_profile(dict(lens=dict(prescription=name,**kwargs),fNumber=2.8,
                                focalLengthMm=50,focusDistance=1),'all')['defines']


class LensFlareTest(unittest.TestCase):
    def test_pair_estimator(self):
        for name,count in [('gauss',66),('sonnar',36)]:
            defs=compile_lens(name,ghosts=True)
            line=next(x for x in defs if 'photoPair[' in x)
            entries=np.array([list(map(float,row.split(','))) for row in
                              re.findall(r'float4\(([^)]+)\)',line)])
            self.assertEqual(len(entries),count)
            faces=[i for i,(_,r,_) in enumerate(prescription(name)[0]) if r]
            self.assertEqual({(i,j) for i,j in entries[:,:2]},
                             {(i,j) for i in faces for j in faces if i>j})
            probability=np.diff(np.r_[0,entries[:,2]])
            self.assertTrue(np.all(probability>0))
            self.assertAlmostEqual(probability.sum(),1)
            np.testing.assert_allclose(probability*entries[:,3],1,rtol=1e-6)
            for i,j in entries[:,:2].astype(int):
                path=[*range(i+1),*range(i-1,j-1,-1),*range(j+1,len(faces)+1)]
                self.assertLess(len(path),3*(len(faces)+1))

    def test_coating_and_defaults(self):
        self.assertNotIn('#define PHOTO_FRESNEL',compile_lens())
        self.assertNotIn('#define PHOTO_STRAY',compile_lens(coating='bare'))
        defs=compile_lens(coating='single',veil=.01,straySamples=4)
        self.assertIn('#define PHOTO_FILM',defs)
        self.assertIn('#define PHOTO_SAMPLES 4',defs)
        self.assertNotIn('#define PHOTO_GHOST',defs)
        for args in [dict(veil=-.01),dict(veil=float('nan')),dict(coating='other'),
                     dict(ghosts=1),dict(straySamples=2),dict(ghosts=True,straySamples=17)]:
            with self.assertRaises(ValueError):
                compile_lens(**args)

    def test_single_film_normal_incidence(self):
        for name in ('gauss','sonnar'):
            n=1.
            for _,radius,ratio in prescription(name)[0]:
                if radius==0:
                    continue
                nt=n/ratio[1]
                if min(n,nt)<1.001:
                    a=(n-1.38)/(n+1.38)
                    b=(1.38-nt)/(1.38+nt)
                    quarter=(a-b)**2/(1-a*b)**2
                    self.assertLess(quarter,((n-nt)/(n+nt))**2)
                    self.assertAlmostEqual(quarter,((n*nt-1.38**2)/(n*nt+1.38**2))**2)
                n=nt
