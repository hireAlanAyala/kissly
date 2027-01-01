# Prod is untested

Your tests passed, but they didn't test what your customers use.

They tested a copy. The real app runs in the cloud, and it has never run on your computer. So a passing test tells you the copy works, and nothing more.

Some of the real app isn't even yours. It leans on other companies, and you can't make their services fail on purpose. So you learn what your app does without them on the day they go down.

That makes your customers the first real testers. They hit the bugs that only happen in production, because nobody could look for them anywhere else.

It also makes you slow. To see one change work for real, you have to deploy it and wait. So you check less, and you ship things you aren't sure about.

And when it breaks, you can't look inside. On your own computer you can stop the app and see what's wrong. In the cloud you get logs. If they don't say what happened, you add a line, deploy again, and wait for it to break for someone else.

We accepted this because each service made one thing easier. Together they took away something we needed more: running our own app.

Your whole app should run on your computer, the same way it runs for your customers. You'll give up some ready-made services to get there. It's worth it.

If you've never run it, you've never tested it.
