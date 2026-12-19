import torch, time, sys
import torch.nn.functional as F
import torch_directml

print("torch", torch.__version__)
print("devices", [(i, torch_directml.device_name(i)) for i in range(torch_directml.device_count())])
dev = torch_directml.device(1)

def run(name, fn):
    try:
        r = fn()
        print("OK  ", name, r)
    except Exception as e:
        msg = str(e).strip().splitlines()
        print("FAIL", name, "|", (msg[-1] if msg else repr(e))[:200])

def case_mse():
    x = torch.randn(64, 153)
    lin = torch.nn.Sequential(torch.nn.Linear(153, 64), torch.nn.ReLU(), torch.nn.Linear(64, 34))
    lin = lin.to(dev)
    y = lin(x.to(dev))
    t = torch.randn(64, 34, device=dev)
    loss = F.mse_loss(y, t)
    loss.backward()
    return float(loss.cpu())

def case_l1():
    x = torch.randn(64, 153)
    lin = torch.nn.Sequential(torch.nn.Linear(153, 64), torch.nn.ReLU(), torch.nn.Linear(64, 34)).to(dev)
    y = lin(x.to(dev))
    t = torch.randn(64, 34)
    t = t.to(dev)
    loss = F.l1_loss(y, t)
    loss.backward()
    return float(loss.cpu())

def case_sl1():
    x = torch.randn(64, 153)
    lin = torch.nn.Sequential(torch.nn.Linear(153, 64), torch.nn.ReLU(), torch.nn.Linear(64, 34)).to(dev)
    y = lin(x.to(dev))
    t = torch.randn(64, 34, device=dev)
    loss = F.smooth_l1_loss(y, t)
    loss.backward()
    return float(loss.cpu())

def case_sl1_none_masked():
    x = torch.randn(64, 153)
    lin = torch.nn.Sequential(torch.nn.Linear(153, 64), torch.nn.ReLU(), torch.nn.Linear(64, 34)).to(dev)
    y = lin(x.to(dev))
    t = torch.randn(64, 34)
    mb = (torch.rand(64, 34) > 0.3)
    per = F.smooth_l1_loss(y.cpu(), t, reduction="none")
    per = per * mb.float()
    loss = per.sum() / mb.float().sum()
    loss.backward()
    return float(loss)

def case_manual_sl1():
    # manual smooth-l1 on device using abs/branch
    x = torch.randn(64, 153)
    lin = torch.nn.Sequential(torch.nn.Linear(153, 64), torch.nn.ReLU(), torch.nn.Linear(64, 34)).to(dev)
    y = lin(x.to(dev))
    t = torch.randn(64, 34, device=dev)
    diff = y - t
    ad = diff.abs()
    q = torch.where(ad < 1.0, 0.5 * diff * diff, ad - 0.5)
    loss = q.mean()
    loss.backward()
    return float(loss.cpu())

def case_manual_sl1_masked():
    x = torch.randn(64, 153)
    lin = torch.nn.Sequential(torch.nn.Linear(153, 64), torch.nn.ReLU(), torch.nn.Linear(64, 34)).to(dev)
    y = lin(x.to(dev))
    t = torch.randn(64, 34, device=dev)
    m = (torch.rand(64, 34, device=dev) > 0.3)
    diff = y - t
    ad = diff.abs()
    q = torch.where(ad < 1.0, 0.5 * diff * diff, ad - 0.5)
    mf = m.to(dtype=y.dtype)
    loss = (q * mf).sum() / mf.sum()
    loss.backward()
    return float(loss.cpu())

def case_relu_backward():
    x = torch.randn(64, 153, device=dev)
    lin1 = torch.nn.Linear(153, 64).to(dev)
    lin2 = torch.nn.Linear(64, 34).to(dev)
    h = torch.relu(lin1(x))
    y = lin2(h)
    loss = (y * y).mean()
    loss.backward()
    return float(loss.cpu())

for fn in [case_mse, case_l1, case_sl1, case_relu_backward, case_manual_sl1, case_manual_sl1_masked, case_sl1_none_masked]:
    run(fn.__name__, fn)

# timing test: 200k samples, 192x192
try:
    N = 20000
    X = torch.randn(N, 153)
    Y = torch.randn(N, 34)
    M = (torch.rand(N, 34) > 0.3)
    net = torch.nn.Sequential(torch.nn.Linear(153, 192), torch.nn.ReLU(), torch.nn.Linear(192, 192), torch.nn.ReLU(), torch.nn.Linear(192, 34)).to(dev)
    opt = torch.optim.Adam(net.parameters(), lr=1e-3)
    Xd, Yd, Md = X.to(dev), Y.to(dev), M.to(dev)
    t0 = time.time()
    for i in range(0, N, 512):
        xb = Xd[i:i+512]; yb = Yd[i:i+512]; mb = Md[i:i+512]
        opt.zero_grad()
        out = net(xb)
        diff = out - yb; ad = diff.abs()
        q = torch.where(ad < 1.0, 0.5 * diff * diff, ad - 0.5)
        mf = mb.to(dtype=out.dtype)
        loss = (q * mf).sum() / mf.sum()
        loss.backward(); opt.step()
    torch_directml.synchronize(1) if hasattr(torch_directml, "synchronize") else None
    print("DML fwd+bwd loop %d samples in %.2fs -> %.0f samples/s" % (N, time.time() - t0, N / (time.time() - t0)))
except Exception as e:
    print("FAIL timing", str(e).strip().splitlines()[-1][:200])