from pathlib import Path
import sys
import unittest
import numpy as np

sys.path.insert(0,str(Path(__file__).resolve().parents[1]))
from ml_workspace.research.hard_negative_study import hard_weights
from ml_workspace.research.linear_study import fit_logistic


class HardNegativeStudyTest(unittest.TestCase):
    def test_selection_only_eligible_training_negatives_and_ties(self):
        weights=hard_weights([100,90,2,2,1],[1,0,0,0,0],[True,False,True,True,True])
        self.assertEqual(weights.tolist(),[1,1,10,10,1])
        self.assertEqual(hard_weights([1],[1],[True]).tolist(),[1])
        with self.assertRaises(ValueError):
            hard_weights([float('nan')],[0],[True])

    def test_repeated_fit_equals_class_normalized_weighted_objective(self):
        x=np.array([[-1.0],[.3],[1.0],[2.0]])
        y=np.array([0,0,1,1]);w=np.array([1,10,1,1])
        indices=np.repeat(np.arange(4),w)
        coefficient,bias,fit=fit_logistic(x[indices],y[indices])
        score=x@coefficient+bias
        logistic=1/(1+np.exp(-score))
        normalized=np.where(y==1,.5*w/w[y==1].sum(),.5*w/w[y==0].sum())
        gradient=np.r_[x.T@(normalized*(logistic-y))+coefficient,(normalized*(logistic-y)).sum()]
        self.assertLess(np.linalg.norm(gradient),1e-6)
        self.assertLess(fit['gradient_norm'],1e-6)


if __name__=='__main__':
    unittest.main()
