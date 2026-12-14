"""Build P05 beside the frozen P04 client, without changing its source."""
import subprocess,sys
from pathlib import Path
base=Path(__file__).resolve().parent
auth=base.parent/"AuthEngine"
src,out=map(Path,sys.argv[1:])
subprocess.run([sys.executable,auth/"prepare.py",src,out],check=True)
def replace(file,a,b):
    s=file.read_text()
    assert s.count(a)==1,a
    file.write_text(s.replace(a,b))
replace(out/"src/dev/developer_session.rs","    async fn send_dev_request_internal(","    pub(crate) async fn send_dev_request_internal(")
with (out/"src/bridge.rs").open("a") as f:
    f.write("\nmod portal {\n"+(base/"portal.rs").read_text()+"\n}\n")
replace(out/"src/bridge.rs","mod portal {","pub(crate) mod portal {")
replace(out/"src/policy.rs","crate::bridge::status(code);","crate::bridge::portal::RESULT.set(code); crate::bridge::status(code);")
ui=out/"Lab.swift"
ui.write_text((auth/"Lab.swift").read_text()+"\n"+(base/"Panel.swift").read_text())
replace(ui,'title.text = "Arca · P04"','title.text = "Arca · P05"\n        SigningPanel.cleanup()\n        let sign=UIButton(type:.system)\n        sign.setTitle("本地签名与资源预检",for:.normal)\n        sign.addTarget(self,action:#selector(signingLab),for:.touchUpInside)')
replace(ui,'[title,status,code','[title,sign,status,code')
(out/"Combined.h").write_text((auth/"Bridge.h").read_text()+"\n"+(base/"P5.h").read_text())
