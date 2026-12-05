#!/usr/bin/env bash

source "$(dirname "${BASH_SOURCE[0]}")/config.sh"

limactl shell "$VM_NAME" sudo -iu agent