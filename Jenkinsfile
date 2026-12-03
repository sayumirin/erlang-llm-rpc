// Same steps as .github/workflows/ci.yml, in the same Erlang image.
// jenkins/ has a local Jenkins that runs this pipeline.
pipeline {
    agent {
        docker {
            image 'erlang:29.1.3'
            // rebar3 and erl need a writable home directory.
            args '-e HOME=/tmp'
        }
    }
    options {
        timeout(time: 30, unit: 'MINUTES')
    }
    stages {
        stage('Compile') {
            steps { sh 'rebar3 compile' }
        }
        stage('Static analysis') {
            steps { sh 'rebar3 do xref, dialyzer' }
        }
        stage('Unit tests') {
            steps { sh 'rebar3 eunit' }
        }
        stage('Property tests') {
            steps { sh 'rebar3 proper' }
        }
        stage('Multi-node tests') {
            steps { sh 'rebar3 ct' }
        }
        stage('Benchmark smoke run') {
            steps { sh 'sh scripts/bench.sh quick' }
        }
    }
    post {
        always {
            junit allowEmptyResults: true,
                  testResults: '_build/test/TEST-*.xml, _build/test/logs/**/ct_report.xml'
        }
    }
}
