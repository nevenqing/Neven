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
    cli.add_argument('--public', action='store_true',
                     help='Development-only pilot with the public app identifiers and CloudKit container')
    cli.add_argument('--run-id', type=uuid.UUID,
                     help='Use the same random zone when building the other device separately')
    cli.add_argument('--platform', choices=['mac', 'iphone', 'both'], default='both')
    args = cli.parse_args()
    if args.team and not re.fullmatch('[A-Z0-9]{10}', args.team):
        cli.error('Use an Apple development Team ID')
    if args.run_id and (not args.public or args.run_id.version != 4):
        cli.error('Reusing a run ID requires --public and a version 4 UUID')
    directory = args.output.resolve()
    directory.mkdir(parents=True, exist_ok=False)
    run = args.run_id or uuid.uuid4()
    print('Public' if args.public else 'Personal', 'Development zone Pilot-' + str(run).upper(), flush=True)
    for platform in (['mac', 'iphone'] if args.platform == 'both' else [args.platform]):
        build(platform, directory, args.team, run, args.phone, public_trial=args.public)
