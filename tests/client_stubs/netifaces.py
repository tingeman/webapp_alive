"""Test stand-in for netifaces, which the app image does not contain.

clients/send_alive.py imports netifaces but never uses it. tests/run.sh puts this folder on
PYTHONPATH only for the client container, never in the image.
"""
