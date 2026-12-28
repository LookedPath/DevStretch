import base64
import unittest

from release import metadata, validate_next, version


class ReleaseTests(unittest.TestCase):
    def setUp(self):
        self.env = dict(RELEASE_TAG="v2026.09.1", GITHUB_REPOSITORY="owner/DevStretch",
                        SPARKLE_PUBLIC_KEY=base64.b64encode(bytes(32)).decode(),
                        SPARKLE_FEED_URL="https://owner.github.io/DevStretch/appcast.xml")

    def test_numeric_build_order(self):
        tags = ["v2026.09.1", "v2026.09.2", "v2026.09.9", "v2026.09.10", "v2026.10.1", "v2027.01.1"]
        builds = [tuple(map(int, version(tag)[1].split("."))) for tag in tags]
        self.assertEqual(builds, sorted(set(builds)))
        self.assertEqual(version(tags[0]), ("2026.09.1", "2026.9.1"))

    def test_monthly_sequence(self):
        validate_next("v2026.12.1")
        validate_next("v2026.12.2", "v2026.12.1")
        validate_next("v2027.01.1", "v2026.12.99")
        for tag, previous in [("v2026.12.2", ""), ("v2026.12.3", "v2026.12.1"),
                              ("v2027.01.2", "v2026.12.2"), ("v2026.12.2", "v2027.01.1"),
                              ("v2026.12.1", "v2026.12.1")]:
            with self.assertRaises(ValueError):
                validate_next(tag, previous)

    def test_reject_invalid_tags(self):
        for bad in ("v1.0.0", "2026.01", "v2026.1", "v2026.13.1", "v2026.00.1", "v2026.12", "v2026.02.0",
                    "v2026.02.01", "v2026.02.100", "v2026.02-rc", "v2026.01/extra"):
            with self.assertRaises(ValueError, msg=bad):
                version(bad)

    def test_release_requires_keys_and_https(self):
        for field in ("SPARKLE_FEED_URL", "SPARKLE_PUBLIC_KEY", "GITHUB_REPOSITORY"):
            with self.assertRaises(ValueError):
                metadata(dict(self.env, **{field: "http://insecure/appcast.xml"}))

    def test_release_configuration(self):
        info = metadata(self.env)
        self.assertEqual(info["SUFeedURL"], self.env["SPARKLE_FEED_URL"])
        self.assertEqual(info["CFBundleShortVersionString"], "2026.09.1")
        self.assertTrue(info["SURequireSignedFeed"] and info["SUVerifyUpdateBeforeExtraction"])
        self.assertTrue(info["SURequireFeedBundleIdentifier"])
        self.assertNotIn("SUEnableAutomaticChecks", info)
        self.assertNotIn("SUFeedURL", metadata({}))
