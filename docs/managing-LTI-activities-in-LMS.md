# Managing external LTI tools

## Moodle

This was tested in Moodle 5.3.

### Add tool

As the site administrator, go to `Site administration / Activity modules / External tool / Manage tools`.

Click `configure a tool manually` and set these values:

Moodle 5.3 External tool (LTI 1.3) settings for https://lti.fcr.lat:
- Tool name: any name you want. You will see this name in the activity choser when adding activities in a course.
- Tool URL:                 https://lti.fcr.lat/lti/launch
- Public keyset:            https://lti.fcr.lat/lti/jwks
- Initiate login URL:       https://lti.fcr.lat/lti/login
- Redirection URI(s):       https://lti.fcr.lat/lti/launch
                            https://lti.fcr.lat/lti/deeplink
- Content selection URL:    https://lti.fcr.lat/lti/launch

Set the public key type to "JWK keyset" and enable Deep Linking. These URLs are
also available from https://lti.fcr.lat/lti/config.

https://lti.retag.lat/lti/config

In Moodle: *Site administration > Plugins > Activity modules > External tool >
   Manage tools > configure a tool manually*, LTI version 1.3, public key type
   "JWK keyset", using the URLs from `https://<LTI_PUBLIC_URL>/lti/config`. Enable
   Deep Linking (content selection URL = tool URL) and AGS ("Use this service for
   grade sync and column management"), and set "Default launch container" to
   "New window" (cookies in iframes are often blocked).
4. Copy the values Moodle shows (Platform ID, Client ID, Deployment ID, and its
   authentication/token/keyset URLs) into `platforms.json`. Run
   `gateway/register-platform.sh` and follow the prompts; it merges the new
   registration into the existing file (preserving other issuers and other
   clients on the same issuer), deploys it to the running `lti-gateway`
   container, and restarts it. Set `PLATFORMS_FILE` to use a different local
   file, or `GATEWAY_CONTAINER` if the container isn't named `lti-gateway`.