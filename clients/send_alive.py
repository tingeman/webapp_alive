import requests
import netifaces as ni
import socket
import datetime as dt
import pytz
import subprocess
import pathlib
import re
import time
import sqlite3
import argparse
import uuid
import os
# ipdb is imported only where it is used (a failed submit with -v), so the script runs
# without it (clients/requirements.txt does not list it).


# Base URL of the alive app: --url, else the env var ALIVE_URL, else the old fixed address.
DEFAULT_URL = 'http://127.0.0.1:8050'
url_post = DEFAULT_URL + '/submit_data'
url_info = DEFAULT_URL + '/info'

# Message id sent with every message: --id, else the env var ALIVE_MESSAGE_ID, else 999 as
# always. Known bug, kept on purpose: the app stores a message only if its id is new, so with
# the fixed id only the first message is ever stored (see clients/README.md).
DEFAULT_MESSAGE_ID = 999
message_id = DEFAULT_MESSAGE_ID

# For testing purposes

hostname = socket.gethostname()

class NTPNotSynchronizedError(Exception):
    pass

class NTPNotRunningError(Exception):
    pass

class CommandNotAvailable(Exception):
    pass



# =============================================================================
# Helper functions
# =============================================================================

def run_bash_command(cmd, args):
    # create bash command
    bash_command = [cmd] + [str(arg) for arg in args]

    # Run the Bash command and capture the output
    process = subprocess.Popen(bash_command, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
    stdout, stderr = process.communicate()

    return stdout.decode("utf-8").strip(), stderr.decode("utf-8").strip()

def get_full_class_name(obj):
    module = obj.__class__.__module__
    if module is None or module == str.__class__.__module__:
        return obj.__class__.__name__
    return module + '.' + obj.__class__.__name__

# =============================================================================
# Collecting facts
# =============================================================================

# Check for network connection
def check_network():
    try:
        requests.get(url_info)
        return True
    except:
        return False



# Submit message as a JSON payload
def submit_data(payload):
    if not payload:
        if args.verbose:
            print('No data to submit')
        return
    
    payload['client'] = hostname
    payload['id'] = message_id

    try:
        response = requests.post(url_post, json=payload)
    except Exception as e:
        if args.verbose:
            print('Failed to submit data for message')
            print(repr(e))
    else:
        if response.status_code == 200:
            if args.verbose:
                print('Data submitted successfully for message')
                print(' ')
                print(vars(response))
                print(' ')
        else:
            #pdb.set_trace()
            if args.verbose:
                print('Failed to submit data for message ID')
                print(' ')
                print(repr(response))
                print(' ')
                import ipdb
                ipdb.set_trace()

# =============================================================================
# Script
# =============================================================================

def collect_info(args):
    payload = {}
    
    message = []
    if args.message is not None:
        message.append(args.message)

    if args.collect_all or args.ip_addresses:
        # add public ip to payload
        try:
            r = requests.get('http://ifconfig.me')
        except Exception as e:
            # handle case where we cannot connect
            message.append('Failed to get ifconfig.me ({0})'.format(get_full_class_name(e)))
        else:
            payload['public_ip'] = r.text

        # add local ip to payload
        try:
            s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
            s.connect(("8.8.8.8", 80))
            local_ip = s.getsockname()[0]
            s.close()
        except:
            message.append('Getting local IP failed')
        else:
            payload['eth0_addr'] = local_ip

    if args.collect_all or args.rtc_sys_time:
        # add system time to payload
        try:
            # get the current datetime
            sys_time = dt.datetime.now()
        except: 
            message.append('System time failure')
        else:
            # localize the datetime object to the system timezone
            sys_time = pytz.timezone('UTC').localize(sys_time).astimezone()
            payload['sys_time'] = sys_time.strftime("%Y-%m-%d %H:%M:%S %Z")

    if len(message) > 0:
        payload['message'] = '; '.join(message)

    return payload


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description='Process some arguments.')
    parser.add_argument('-a', '--all', dest='collect_all', action='store_true', help='Collect and submit all messages')
    parser.add_argument('-i', '--ip', dest='ip_addresses', action='store_true', help='Collect and submit IP addresses')
    parser.add_argument('-t', '--time', dest='rtc_sys_time', action='store_true', help='Collect and submit RTC and system time info')
    parser.add_argument('-v', '--verbose', dest='verbose', action='store_true', help='Print debug messages to console')
    parser.add_argument('-m', '--message', dest='message', type=str, help='Text message to submit', metavar='MESSAGE')
    parser.add_argument('--url', dest='url', type=str, metavar='URL',
                        default=os.environ.get('ALIVE_URL', DEFAULT_URL),
                        help='Base URL of the alive app (env ALIVE_URL, default %(default)s)')
    parser.add_argument('--id', dest='message_id', type=str, metavar='ID',
                        default=os.environ.get('ALIVE_MESSAGE_ID', DEFAULT_MESSAGE_ID),
                        help='Message id (env ALIVE_MESSAGE_ID, default %(default)s; see clients/README.md)')

    args, unknown = parser.parse_known_args()

    url_post = args.url.rstrip('/') + '/submit_data'
    url_info = args.url.rstrip('/') + '/info'
    message_id = args.message_id

    # If no arguments were provided, do the default behavior
    if not any([args.collect_all, args.ip_addresses, args.rtc_sys_time]):
        args.collect_all = True

    # If -h was passed, print the help text
    if '-h' in unknown:
        parser.print_help()
        exit()

    # If a text string was provided, assume it corresponds to -m
    if unknown and not args.message:
        args.message = unknown[0]

    try:
        payload = collect_info(args)
    except Exception as e:
        if args.verbose:
            print('Exception was raised when trying to collect info:')
            print(repr(e))
        payload = dict(message='Exception was raised when trying to collect info for send_alive.py',
                       exception=repr(e))
        
    if args.verbose:
        print(payload)

    # Check for network connection and submit data if available
    counter = 0
    while counter<5:
        if check_network():
            submit_data(payload)    
            break
        else:
            time.sleep(1)
            counter += 1
