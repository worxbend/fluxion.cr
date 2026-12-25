"""Validates YAML documents against a JSON Schema, one line per violation."""
import json
import sys

import yaml
from jsonschema import Draft7Validator

validator = Draft7Validator(json.load(open(sys.argv[1])))
failed = False
for path in sys.argv[2:]:
    for number, document in enumerate(yaml.safe_load_all(open(path)), start=1):
        if document is None:
            continue
        for error in validator.iter_errors(document):
            failed = True
            where = "/".join(str(part) for part in error.absolute_path)
            print(f"{path}#{number}: {where}: {error.message}")
sys.exit(1 if failed else 0)
