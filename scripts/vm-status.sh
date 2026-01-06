#!/usr/bin/env bash
gcloud compute instances list --project   --format='table(name,status)' #🐸