# Security Policy

## Secrets

Do not commit:

- API keys
- Access tokens
- Apple certificates
- Provisioning profiles
- `.env` files with real values
- Server IPs, passwords, SSH keys, or production deployment logs

Use `.env.example` as a template and keep real secrets on your server or hosting platform.

## Reporting Vulnerabilities

Please open a GitHub issue with a minimal description of the affected area. Do not include exploitable secrets or private user data in the public issue. If private disclosure is needed, ask for a maintainer contact channel first.

## User Data

This project is an AI companion app template. If you enable real AI services, disclose what user data is sent, who receives it, why it is sent, and obtain user permission before transmission.

