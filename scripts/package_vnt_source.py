"""Bundle the exact VNT snapshot shipped with this application."""
from pathlib import Path
import tarfile
ROOT = Path(__file__).resolve().parents[1]
def main():
    crate = ROOT/'third_party/bridge-vnt'
    output = ROOT/'build/release-assets/bridge-vnt-source.tar.gz'
    output.parent.mkdir(parents=True,exist_ok=True)
    with tarfile.open(output,'w:gz') as archive:
        for path in sorted(crate.rglob('*')):
            if path.is_file() and 'target' not in path.relative_to(crate).parts:
                archive.add(path,arcname='bridge-vnt/'+path.relative_to(crate).as_posix())
    print(output)
if __name__=='__main__':main()
