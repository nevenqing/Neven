"""Build development-only pilots. Never install or update the personal app."""
import argparse
from pathlib import Path
import re
import uuid
from cloud_project import build


if __name__ == '__main__':
    cli = argparse.ArgumentParser()
    cli.add_argument('output', type=Path)
    cli.add_argument('--team')
    cli.add_argument('--phone')
    cli.add_argument('--platform', choices=['mac', 'iphone', 'both'], default='both')
    args = cli.parse_args()
    if args.team and not re.fullmatch('[A-Z0-9]{10}', args.team):
        cli.error('Use an Apple development Team ID')
    directory = args.output.resolve()
    directory.mkdir(parents=True, exist_ok=False)
    run = uuid.uuid4()
    print('Isolated zone', run, flush=True)
    for platform in (['mac', 'iphone'] if args.platform == 'both' else [args.platform]):
        build(platform, directory, args.team, run, args.phone)
