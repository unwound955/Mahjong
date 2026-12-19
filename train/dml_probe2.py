import torch, time
import torch.nn.functional as F
import torch_directml

dev_dml = torch_directml.device(1)

def explode_case():
    # exact pattern from train_policy.py batch_loss
    for devname, dev in [("cpu", torch.device("cpu")), ("dml:1", dev_dml)]:
        for variant in ["where_diff", "mask_mul", "softmax_listwise"]:
            torch.manual_seed(0)
            net = torch.nn.Sequential(torch.nn.Linear(153, 64), torch.nn.ReLU(), torch.nn.Linear(64, 34)).to(dev)
            xb = torch.randn(64, 153, device=dev)
            mb = (torch.rand(64, 34, device=dev) > 0.3).float()
            gb = torch.randn(64, 34, device=dev)
            try:
                logits = net(xb)
                legal = mb > 0.5
                target = torch.clamp(gb, min=-12.0) / 4.0
                if variant == "where_diff":
                    diff = torch.where(legal, logits - target, torch.zeros_like(logits))
                    reg = F.smooth_l1_loss(diff, torch.zeros_like(diff), reduction="none")
                    loss = (reg * legal).sum() / legal.sum().clamp_min(1.0)
                elif variant == "mask_mul":
                    diff = logits - target
                    ad = diff.abs()
                    q = torch.where(ad < 1.0, 0.5 * diff * diff, ad - 0.5)
                    loss = (q * mb).sum() / mb.sum().clamp_min(1.0)
                else:
                    t = torch.where(legal, torch.clamp(gb, min=-12.0) / 2.0, torch.full_like(gb, -1e9))
                    p = torch.softmax(t, dim=1)
                    logp = torch.log_softmax(torch.where(legal, logits, torch.full_like(logits, -1e9)), dim=1)
                    logp = torch.where(legal, logp, torch.zeros_like(logp))
                    loss = -(p * logp).sum(dim=1).mean()
                loss.backward()
                print("OK  ", devname, variant, float(loss.cpu()))
            except Exception as e:
                lines = str(e).strip().splitlines()
                print("FAIL", devname, variant, "|", (lines[-1] if lines else repr(e))[:160])

explode_case()

# speed comparison: same math, 192x192, 282k samples, batch 512, 1 epoch
def bench(devname, dev, N=60000, manual=True):
    torch.manual_seed(0)
    net = torch.nn.Sequential(torch.nn.Linear(153, 192), torch.nn.ReLU(), torch.nn.Linear(192, 192), torch.nn.ReLU(), torch.nn.Linear(192, 34)).to(dev)
    opt = torch.optim.Adam(net.parameters(), lr=8e-4)
    X = torch.randn(N, 153); Y = torch.randn(N, 34) * 0.25; M = (torch.rand(N, 34) > 0.3).float()
    Xd, Yd, Md = X.to(dev), Y.to(dev), M.to(dev)
    t0 = time.time()
    for i in range(0, N, 512):
        xb, yb, mb = Xd[i:i+512], Yd[i:i+512], Md[i:i+512]
        opt.zero_grad()
        out = net(xb)
        diff = out - yb; ad = diff.abs()
        q = torch.where(ad < 1.0, 0.5 * diff * diff, ad - 0.5)
        loss = (q * mb).sum() / mb.sum().clamp_min(1.0)
        loss.backward(); opt.step()
    # sync
    if devname != "cpu":
        try:
            torch_directml.synchronize(1)
        except Exception:
            pass
    dt = time.time() - t0
    print("%-6s %d samples in %.2fs -> %.0f samples/s" % (devname, N, dt, N / dt))

bench("dml:1", dev_dml)
torch.set_num_threads(12)
bench("cpu", torch.device("cpu"))