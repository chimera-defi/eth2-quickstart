export const metadata = { alternates: { canonical: '/quickstart/' } }

export default function LearnPage() {
  return (
    <>
      <meta httpEquiv="refresh" content="0; url=/quickstart/" />
      <script
        dangerouslySetInnerHTML={{
          __html: "location.replace('/quickstart/'+location.search+location.hash)",
        }}
      />
      <a href="/quickstart/">Continue to Quickstart</a>
    </>
  )
}
